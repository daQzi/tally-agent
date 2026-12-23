using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Media.Imaging;
using DingPin.Windows.Bridge;
using DingPin.Windows.Models;
using DingPin.Windows.Services.Service;
using DingPin.Windows.Services.Viewport;
using QRCoder;

namespace DingPin.Windows.Services;

public sealed record RemoteAccessState(bool Connected, string Device, string? Target, bool AllowsControl, bool Privacy, bool Paused);

/// <summary>
/// Orchestrates the Windows QUIC host (<c>dingpin_transport.dll</c>), single-window/desktop video &amp; WASAPI audio streaming,
/// <c>tally://connect?...</c> QR code generation, and <c>dingpin_ext</c> protocol parity across mobile clients.
/// </summary>
public sealed partial class RemoteHostController : IDisposable
{
    public const uint FullDesktopWindowId = 0x7FFF_FF00;
    public const string FullDesktopBundleId = "__openuu_full_desktop__";

    private readonly SettingsStore _settings;
    private readonly AgentHookService? _agentHooks;

    private static readonly Lazy<System.Drawing.Imaging.ImageCodecInfo?> JpegCodec = new(() =>
        System.Drawing.Imaging.ImageCodecInfo.GetImageEncoders()
            .FirstOrDefault(c => c.FormatID == System.Drawing.Imaging.ImageFormat.Jpeg.Guid));

    private DingPinTransportBridge? _bridge;
    private RelayTokenResponse? _pendingCloudRelayToken;
    private Timer? _identityPollTimer;
    private CancellationTokenSource? _streamCts;
    private WinMediaBridge.AudioLoopbackCallback? _pinnedAudioCb;
    private readonly object _targetGate = new();
    private readonly HashSet<uint> _heldButtons = new();
    [DllImport("user32.dll", EntryPoint = "mouse_event")]
    private static extern void MouseEvent(uint flags, uint dx, uint dy, uint data, UIntPtr extraInfo);
    private readonly object _connectionLogLock = new();
    private readonly Queue<string> _connectionLog = new();
    private long _targetRequest;
    [DllImport("user32.dll")]
    private static extern bool IsWindow(IntPtr hwnd);

    private readonly Stopwatch _ptsClock = Stopwatch.StartNew();

    private LanVideoBudget _lanBudget = new();
    private RelayVideoBudget _relayBudget = new();
    private long _metricsStart;
    private int _captured, _encoded, _encoderRebuilds, _keyframesSent;
    private long _encodeTicks;
    private long _highRefreshBlockedUntil;
    private uint _activeTargetWindowId;
    private string? _activeTargetBundleId;
    private string? _activeTargetName;
    private string _remoteDevice = "";
    // Keep the emergency stop independent of settings.json, written by both the UI and the service.
    private readonly string _pausePath = Path.Combine(ServicePathsAndConfig.ResolveSettingsDirectory(), "remote.paused");
    private volatile bool _paused;
    private volatile bool _acceptingClients;
    private (int Width, int Height) _inputSize;
    private readonly Dictionary<uint, uint> _heldKeys = new();
    private int _forceNextKeyframe;
    private long _lastInteractionMs;
    private volatile bool _remoteAudioEnabled = true;
    private volatile int _requestedLongEdge;
    private bool _muteHostSpeakers;
    private volatile int _requestedFps = 30;
    private volatile int _requestedBitrateKbps = 3000;
    private volatile bool _highQuality;
    private volatile bool _lockedOriginal;
    private volatile bool _stableFps;
    private volatile int _lastEncodedPixels;
    private volatile int _targetFps = 30;
    private volatile int _targetBitrateKbps = 3000;
    private readonly object _rateLock = new();
    private string _linkMode = "lan";
    private uint _linkRttMs;
    private long _congestionPenaltyUntilTickMs;
    private long _lastCongestionIdrAt;
    private long _relayRampStartedAt;
    private int _congestionStepDownLevel;
    private readonly MobileViewportCoordinator _mobileViewport = new();
    private readonly HostAppLibraryCatalog _appLibrary = new();
    private EventWaitHandle? _takeoverEvent;
    private RegisteredWaitHandle? _takeoverWaitRegistration;
    private bool _networkMonitorSubscribed;
    private long _lastNetworkNotifyTickMs;
    private string? _cachedQrPayload;
    private BitmapImage? _cachedQrBitmap;
    private readonly object _qrCacheLock = new();
    private int _appListPushRunning;
    private int _appListPushPendingInclude;

    public bool IsRunning { get; private set; }
    public event Action<bool>? RunningStateChanged;
    public RemoteAccessState AccessState
    {
        get
        {
            lock (_targetGate)
                return new(IsClientConnected, _remoteDevice, _activeTargetName, _settings.Current.AllowRemoteControl, IsPrivacyCurtainActive, _paused);
        }
    }
    public bool IsClientConnected { get; private set; }
    public bool IsPrivacyCurtainActive { get; private set; }
    public ushort BoundPort { get; private set; }
    public string PairingFingerprint { get; private set; } = string.Empty;
    public string DeviceId { get; private set; } = string.Empty;
    public string EndpointId { get; private set; } = string.Empty;
    public string DeviceCode { get; private set; } = string.Empty;
    public string FormattedCode { get; private set; } = "—";
    public string AccessPin { get; private set; } = string.Empty;
    public string LanIp { get; private set; } = "127.0.0.1";
    public string StatusText { get; private set; } = L10nService.Instance["common.idle"];

    public static string BuildPairingUri(string deviceId, string fingerprint, string code, string pin, string lan, string tailscale,
        ushort port, bool allowDingPin, bool allowTailscale, string bindingCode = "")
    {
        if (port == 0) return string.Empty;
        if (!allowDingPin) lan = string.Empty;
        if (!allowTailscale) tailscale = string.Empty;
        if (string.IsNullOrEmpty(tailscale) && (!allowDingPin || (string.IsNullOrEmpty(code) && string.IsNullOrEmpty(lan))))
            return string.Empty;

        var values = new Dictionary<string, string>
        {
            ["network"] = allowDingPin ? "1" : "0",
            ["id"] = deviceId,
            ["fp"] = fingerprint,
            ["code"] = code,
            ["pin"] = pin,
            ["lan"] = lan,
            ["ts"] = tailscale,
            ["name"] = Environment.MachineName,
            ["port"] = port.ToString(System.Globalization.CultureInfo.InvariantCulture),
            ["bc"] = bindingCode ?? string.Empty,
        };
        return "tally://connect?" + string.Join("&", values.Where(kv => kv.Value.Length > 0)
            .Select(kv => $"{kv.Key}={Uri.EscapeDataString(kv.Value)}"));
    }

    public event Action? StateChanged;
    public event Action<bool>? PrivacyCurtainChanged;

    public RemoteHostController(SettingsStore settings)
        : this(settings, null)
    {
    }

    internal RemoteHostController(SettingsStore settings, AgentHookService? agentHooks)
    {
        _paused = File.Exists(_pausePath);
        _settings = settings;
        _agentHooks = agentHooks;
        LanIp = DetectBestLanIpv4();

        if (_agentHooks != null)
        {
            _agentHooks.SessionsChanged += PushAgentHooksFeed;
            _agentHooks.MobileAlertTriggered += NotifyMobileAgentAlert;
        }
    }

    public void PauseAccess()
    {
        _paused = true;
        StopHost();
        if (IsPrivacyCurtainActive) SetPrivacyCurtain(false);
        try { File.WriteAllText(_pausePath, ""); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { Trace.TraceError("Cannot persist remote pause: {0}", e.Message); }
    }

    public void ResumeAccess()
    {
        try { File.Delete(_pausePath); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { Trace.TraceError("Cannot resume remote access: {0}", e.Message); return; }
        _paused = false;
        StartHost();
        StateChanged?.Invoke();
    }

    public void StartHost()
    {
        if (IsRunning || _paused) return;
        if (File.Exists(_pausePath))
        {
            _paused = true;
            StateChanged?.Invoke();
            return;
        }
        var allowDingPin = _settings.Current.AllowDingPinNetwork;
        var allowTailscale = _settings.Current.AllowTailscale;
        if (!allowDingPin && !allowTailscale) return;
        _bridge ??= new DingPinTransportBridge(Environment.MachineName);
        if (!_bridge.IsNativeAvailable)
        {
            RecordConnectionEvent("native_transport_unavailable");
            StatusText = L10nService.Instance.Get("settings.remote.host_failed", "Failed to start remote host service");
            IsRunning = false;
            StateChanged?.Invoke();
            return;
        }

        _bridge.ControlEventReceived += HandleControlEventJson;
        _bridge.StatusChanged += HandleStatusChanged;
        _acceptingClients = true;

        LanIp = DetectBestLanIpv4();
        AccessPin = _settings.Current.SavedAccessPin;

        // Push runtime relay ticket and cloud verification credentials BEFORE StartHost
        // so iroh authenticates against tally-relay immediately and can verify sgt_... zero-QR grants.
        if (_pendingCloudRelayToken != null || !string.IsNullOrEmpty(_pendingCloudBearerToken))
        {
            _bridge.ApplyRuntimeRelayAuth(_pendingCloudRelayToken, _pendingCloudUrl, _pendingCloudBearerToken);
        }

        var started = _bridge.StartHost(39481, AccessPin, allowDingPin, allowTailscale)
            ?? _bridge.StartHost(0, AccessPin, allowDingPin, allowTailscale);
        if (started == null)
        {
            _acceptingClients = false;
            RecordConnectionEvent("host_start_failed");
            _bridge.ControlEventReceived -= HandleControlEventJson;
            _bridge.StatusChanged -= HandleStatusChanged;
            StatusText = L10nService.Instance.Get("settings.remote.host_failed", "Failed to start remote host service");
            StateChanged?.Invoke();
            return;
        }

        BoundPort = started.Value.BoundPort;
        if (string.IsNullOrWhiteSpace(AccessPin))
        {
            AccessPin = started.Value.Pin;
            _settings.Current.SavedAccessPin = AccessPin;
            _settings.Save();
        }
        else if (started.Value.Pin != AccessPin)
        {
            AccessPin = started.Value.Pin;
            _settings.Current.SavedAccessPin = AccessPin;
            _settings.Save();
        }

        _mobileViewport.RestoreCrashLeftoversOnStartup();
        RegisterTakeoverSignalListener();
        SubscribeNetworkChangeEvents();
        IsRunning = true;
        RunningStateChanged?.Invoke(true);
        RecordConnectionEvent("host_started");
        StatusText = L10nService.Instance.Format("settings.remote.service_started", BoundPort);
        RefreshIdentity();
        UpdateHostDiagState();
        _identityPollTimer = new Timer(_ =>
        {
            RefreshIdentity();
            try { _identityPollTimer?.Change(string.IsNullOrWhiteSpace(DeviceCode) ? 4000 : 30000, Timeout.Infinite); }
            catch (ObjectDisposedException) { }
        }, null, 3000, Timeout.Infinite);
        StateChanged?.Invoke();
    }

    public void StopHost()
    {
        _acceptingClients = false;
        lock (_targetGate)
        {
            IsClientConnected = false;
            _remoteDevice = "";
        }
        if (IsRunning) RecordConnectionEvent("host_stopped");
        UnsubscribeNetworkChangeEvents();
        UnregisterTakeoverSignalListener();
        StopStreaming();
        _identityPollTimer?.Dispose();
        _identityPollTimer = null;
        if (_bridge != null)
        {
            _bridge.ControlEventReceived -= HandleControlEventJson;
            _bridge.StatusChanged -= HandleStatusChanged;
            _bridge.StopHost();
        }
        _mobileViewport.RestoreAllNow();
        IsRunning = false;
        RunningStateChanged?.Invoke(false);
        BoundPort = 0;
        UpdateHostDiagState();
        StatusText = L10nService.Instance["common.idle"];
        StateChanged?.Invoke();
    }

    public void RotatePin()
    {
        var newPin = _bridge?.GenerateAccessCode(strong: false) ?? Random.Shared.Next(100000, 999999).ToString();
        _settings.Current.SavedAccessPin = newPin;
        _settings.Save();
        AccessPin = newPin;
        if (IsRunning)
        {
            StopHost();
            StartHost();
        }
        StateChanged?.Invoke();
    }

    public void SetPrivacyCurtain(bool enabled, bool? lockOnExit = null)
    {
        IsPrivacyCurtainActive = enabled;
        if (lockOnExit.HasValue)
        {
            _settings.Current.PrivacyLockOnExit = lockOnExit.Value;
            _settings.Save();
        }
        PrivacyCurtainChanged?.Invoke(enabled);
        PushPrivacyState();
        StateChanged?.Invoke();
    }

    public void SetKeepAwake(bool enabled)
    {
        _settings.Current.KeepAwake = enabled;
        _settings.Save();
        try { WinMediaBridge.dp_win_set_keep_awake(enabled ? 1 : 0); } catch { }
        PushPinsSnapshot();
        StateChanged?.Invoke();
    }

    public BitmapSource GenerateQrBitmap(string payload)
    {
        lock (_qrCacheLock)
        {
            if (_cachedQrBitmap != null && string.Equals(_cachedQrPayload, payload, StringComparison.Ordinal))
            {
                return _cachedQrBitmap;
            }
        }
        using var gen = new QRCodeGenerator();
        using var data = gen.CreateQrCode(payload, QRCodeGenerator.ECCLevel.M);
        using var qr = new PngByteQRCode(data);
        var png = qr.GetGraphic(10, new byte[] { 0x1D, 0x1D, 0x1F }, new byte[] { 0xFF, 0xFF, 0xFF });
        using var ms = new MemoryStream(png);
        var bmp = new BitmapImage();
        bmp.BeginInit();
        bmp.CacheOption = BitmapCacheOption.OnLoad;
        bmp.StreamSource = ms;
        bmp.EndInit();
        bmp.Freeze();
        lock (_qrCacheLock)
        {
            _cachedQrPayload = payload;
            _cachedQrBitmap = bmp;
        }
        return bmp;
    }

    private void RefreshIdentity()
    {
        if (_bridge == null || !IsRunning) return;
        var json = _bridge.GetIdentityJson();
        if (string.IsNullOrEmpty(json)) return;
        try
        {
            var snap = JsonSerializer.Deserialize<TransportIdentitySnapshot>(json);
            if (snap == null) return;
            var formatted = string.IsNullOrWhiteSpace(snap.FormattedCode) ? snap.DeviceCode : snap.FormattedCode;
            if (DeviceId == snap.DeviceId && EndpointId == snap.EndpointId && PairingFingerprint == snap.CertFingerprint &&
                DeviceCode == snap.DeviceCode && FormattedCode == formatted) return;
            DeviceId = snap.DeviceId;
            EndpointId = snap.EndpointId;
            PairingFingerprint = snap.CertFingerprint;
            DeviceCode = snap.DeviceCode;
            FormattedCode = formatted;
            StateChanged?.Invoke();
        }
        catch
        {
            // Ignore transient parse error.
        }
    }

    private void HandleStatusChanged(string msg)
    {
        const string prefix = "client connected:";
        if (!_acceptingClients || _paused) return;
        if (msg.StartsWith(prefix, StringComparison.OrdinalIgnoreCase))
        {
            RecordConnectionEvent("client_connected");
            lock (_targetGate)
            {
                if (!_acceptingClients || _paused) return;
                var name = msg[prefix.Length..];
                var suffix = name.LastIndexOf(" (", StringComparison.Ordinal);
                if (suffix >= 0 && name.EndsWith(')')) name = name[..suffix];
                _remoteDevice = new string(name.Where(c => !char.IsControl(c) &&
                    char.GetUnicodeCategory(c) != System.Globalization.UnicodeCategory.Format).Take(64).ToArray()).Trim();
                StopStreamingLocked();
                _remoteAudioEnabled = true;
                _muteHostSpeakers = false;
                _highQuality = false;
                _lockedOriginal = false;
                _stableFps = false;
                _lastEncodedPixels = 0;
                lock (_rateLock)
                {
                    _lanBudget = new();
                    _relayBudget.Reset();
                }
                _linkMode = "lan";
                _linkRttMs = 0;
                _congestionStepDownLevel = 0;
                _requestedFps = 30;
                _requestedBitrateKbps = 3000;
                _requestedLongEdge = 0;
                RecomputeAdaptiveStreamTargets();
                IsClientConnected = true;
            }
            _mobileViewport.CancelDisconnectRestore();
            UpdateHostDiagState();
            PushPinsSnapshot();
            PushAgentHooksFeed();
            PushPrivacyState();
            PushHostAppList(includeInstalled: true);
        }
        else if (msg.Equals("client disconnected", StringComparison.OrdinalIgnoreCase))
        {
            RecordConnectionEvent("client_disconnected");
            lock (_targetGate)
            {
                IsClientConnected = false;
                _remoteDevice = "";
                StopStreamingLocked();
                _mobileViewport.ScheduleDisconnectRestore();
            }
            UpdateHostDiagState();
            if (IsPrivacyCurtainActive && _settings.Current.PrivacyLockOnExit)
            {
                try { WinMediaBridge.dp_win_lock_workstation(); } catch { }
            }
        }
        StateChanged?.Invoke();
    }

    private void RecordConnectionEvent(string phase)
    {
        lock (_connectionLogLock)
        {
            if (_connectionLog.Count == 80) _connectionLog.Dequeue();
            _connectionLog.Enqueue($"{DateTimeOffset.UtcNow:O} {phase}");
        }
    }

    internal string[] ConnectionLogSnapshot()
    {
        lock (_connectionLogLock) return _connectionLog.ToArray();
    }

    private void HandleControlEventJson(string json)
    {
        if (!_acceptingClients || _paused || !IsClientConnected) return;
        ControlEventEnvelope? evt;
        try
        {
            evt = JsonSerializer.Deserialize<ControlEventEnvelope>(json);
        }
        catch
        {
            return;
        }
        if (evt == null) return;

        if (evt.Type is "mouse" or "scroll" or "key" or "text_commit" or "request_keyframe")
            Interlocked.Exchange(ref _lastInteractionMs, Environment.TickCount64);
        switch (evt.Type)
        {
            case "list_apps_req":
                PushHostAppList(evt.IncludeInstalled ?? true);
                break;

            case "app_action":
                if (_settings.Current.AllowRemoteControl)
                {
                    var act = evt.Action ?? 0;
                    var bid = evt.BundleId ?? string.Empty;
                    var pid = evt.Pid ?? 0;
                    var wid = evt.WindowId ?? 0;
                    PerformLibraryAction(act, bid, pid, wid);
                }
                break;

            case "start_session":
                _ = StartRequestedTargetAsync(evt.BundleId, evt.WindowId);
                break;

            case "stop_session":
                lock (_targetGate)
                {
                    var stopped = evt.WindowId.GetValueOrDefault();
                    if (stopped != 0 && _activeTargetWindowId != 0 && stopped != _activeTargetWindowId) break;
                    StopStreamingLocked();
                    _mobileViewport.ScheduleSessionRestore();
                    UpdateHostDiagState();
                }
                break;

            case "request_keyframe":
                lock (_targetGate)
                {
                    if (_activeTargetWindowId == 0 || (evt.WindowId is > 0 && evt.WindowId != _activeTargetWindowId)) break;
                    if (evt.WindowId.GetValueOrDefault() == 0) PushTopology(_activeTargetWindowId, _activeTargetBundleId);
                    Interlocked.Exchange(ref _forceNextKeyframe, 1);
                }
                break;

            case "stream_quality":
                _lockedOriginal = evt.QualityMode == 5;
                _stableFps = evt.QualityMode == 6;
                _highQuality = evt.QualityMode is 1 or 5;
                _requestedFps = RemoteVideoPolicy.Limit(evt.MaxFps, 30, 15, 120);
                _requestedBitrateKbps = RemoteVideoPolicy.Limit(evt.MaxBitrateKbps, _stableFps ? 4500 : 3000, 600, 32000);
                _requestedLongEdge = _lockedOriginal
                    ? RemoteVideoPolicy.Limit(evt.MaxLongEdge, 2560, 640, 2560)
                    : _stableFps
                        ? RemoteVideoPolicy.Limit(evt.MaxLongEdge, 1920, 640, 2560)
                        : RemoteVideoPolicy.Limit(evt.MaxLongEdge, 0, 640, 3840);
                RecomputeAdaptiveStreamTargets();
                UpdateHostDiagState();
                break;

            case "link_quality":
                var wasRelay = IsRelayLink;
                _linkMode = string.IsNullOrWhiteSpace(evt.LinkMode) ? "lan" : evt.LinkMode.Trim().ToLowerInvariant();
                if (wasRelay != IsRelayLink)
                {
                    _relayRampStartedAt = IsRelayLink ? Environment.TickCount64 : 0;
                    _congestionStepDownLevel = 0;
                    lock (_rateLock) _relayBudget.Reset();
                }
                _linkRttMs = evt.RttMs ?? 0;
                RecomputeAdaptiveStreamTargets();
                UpdateHostDiagState();
                break;

            case "video_delivery":
                lock (_targetGate)
                {
                    if (_activeTargetWindowId == 0 || evt.WindowId != _activeTargetWindowId) break;
                    var now = Stopwatch.GetTimestamp();
                    var seconds = Math.Max(0.25, (now - _metricsStart) / (double)Stopwatch.Frequency);
                    SendExt("video_stats", new {
                        windowId = _activeTargetWindowId, captureFps = (int)Math.Round(_captured / seconds),
                        encodeFps = (int)Math.Round(_encoded / seconds), writeFps = evt.WriteFps ?? 0,
                        encodeMs = (int)Math.Round(_encodeTicks * 1000.0 / Stopwatch.Frequency / Math.Max(1, _encoded)),
                        queueMs = evt.QueueMs ?? 0,
                        writeTimeouts = evt.WriteTimeouts ?? 0,
                        streamResets = evt.StreamResets ?? 0,
                        idrNudges = evt.IdrNudges ?? 0,
                        encoderRebuilds = _encoderRebuilds,
                        keyframesSent = _keyframesSent
                    });
                    _captured = _encoded = _encoderRebuilds = _keyframesSent = 0;
                    _encodeTicks = 0;
                    _metricsStart = now;
                }
                break;

            case "congestion_hint":
                if (evt.WindowId is > 0 && evt.WindowId != _activeTargetWindowId) break;
                var congestionAt = Environment.TickCount64;
                _congestionStepDownLevel = Math.Min(IsRelayLink ? 3 : 2, _congestionStepDownLevel + 1);
                _congestionPenaltyUntilTickMs = congestionAt + (IsRelayLink ? 8000 : 4000);
                // On Relay, avoid stacking a redundant forced IDR on congestion_hint;
                // transport already sends RequestKeyframe if a stream reset actually broke the GOP.
                if (!IsRelayLink && (_lastCongestionIdrAt == 0 || congestionAt - _lastCongestionIdrAt >= 1500))
                {
                    _lastCongestionIdrAt = congestionAt;
                    Interlocked.Exchange(ref _forceNextKeyframe, 1);
                }
                RecomputeAdaptiveStreamTargets();
                UpdateHostDiagState();
                break;

            case "audio_control":
                lock (_targetGate)
                {
                    _remoteAudioEnabled = evt.AudioEnabled ?? true;
                    _muteHostSpeakers = evt.MuteHost ?? false;
                    UpdateRemoteAudioLocked();
                }
                break;

            case "resize_window":
                if (_settings.Current.AllowRemoteControl && evt.WindowId.HasValue && evt.WindowId.Value != FullDesktopWindowId)
                {
                    var hwnd = ResolveHwndFromWireId(evt.WindowId.Value);
                    if (hwnd != 0)
                    {
                        WinMediaBridge.dp_win_resize_window(hwnd, (int)(evt.Width ?? 1280), (int)(evt.Height ?? 800));
                    }
                }
                break;

            case "mouse":
            case "scroll":
                lock (_targetGate)
                {
                    if (!_settings.Current.AllowRemoteControl || !TryResolveActiveTargetHwnd(evt.WindowId, out var targetHwnd)) break;
                    var x = evt.X ?? 0;
                    var y = evt.Y ?? 0;
                    if (!float.IsFinite(x) || !float.IsFinite(y)) break;
                    // Preserve the legacy bridge's fractions. Android positions use
                    // the dimensions advertised in topology and the video header.
                    var logical = evt.Normalized == false;
                    if (logical && (_inputSize.Width <= 0 || _inputSize.Height <= 0)) break;
                    x = RemoteVideoPolicy.InputFraction(x, _inputSize.Width, logical);
                    y = RemoteVideoPolicy.InputFraction(y, _inputSize.Height, logical);
                    if (evt.Type == "mouse")
                    {
                        var button = evt.Button ?? 0;
                        var type = (byte)(evt.EventType ?? 0);
                        if (WinMediaBridge.dp_win_inject_mouse(targetHwnd, x, y, type, button, evt.ClickCount ?? 1, evt.Modifiers ?? 0) == 0)
                        {
                            if (type == 1) _heldButtons.Add(button);
                            if (type == 2) _heldButtons.Remove(button);
                        }
                    }
                    else
                        WinMediaBridge.dp_win_inject_scroll_phased(targetHwnd, x, y, evt.DeltaX ?? 0, evt.DeltaY ?? 0,
                            (evt.IsContinuous ?? true) ? 1 : 0, evt.Modifiers ?? 0, evt.ScrollPhase ?? 0, evt.MomentumPhase ?? 0);
                }
                break;

            case "mobile_viewport":
                if (_settings.Current.AllowRemoteControl)
                {
                    var winId = evt.TargetWindowId ?? _activeTargetWindowId;
                    // A delayed layout must not move a window after its stream was retired.
                    if (evt.ForceRestoreAll != true && evt.Enabled == true &&
                        (winId == 0 || winId != _activeTargetWindowId)) break;
                    var (hwnd, bundleId) = ResolveTargetWindowForViewport(winId);
                    _mobileViewport.ApplyViewport(
                        enabled: evt.Enabled ?? false,
                        canvasWidthPt: evt.CanvasWidthPt ?? 0,
                        canvasHeightPt: evt.CanvasHeightPt ?? 0,
                        preferredBaseWidth: evt.PreferredBaseWidth ?? 0,
                        deviceKind: evt.DeviceKind ?? "phone",
                        targetWindowId: winId,
                        resolvedHwnd: hwnd,
                        appProcessOrBundle: bundleId,
                        fontZoomDelta: evt.FontZoomDelta ?? 0,
                        hasDefaultZoomOverride: evt.HasDefaultZoomOverride ?? false,
                        defaultZoomSteps: evt.DefaultZoomSteps ?? 0,
                        heightOverflowPolicy: evt.HeightOverflowPolicy ?? 0,
                        deferRestoreUntilDisconnect: evt.DeferRestoreUntilDisconnect ?? false,
                        hasDisconnectGraceOverride: evt.HasDisconnectGraceOverride ?? false,
                        disconnectGraceSecs: evt.DisconnectGraceSecs ?? 0,
                        forceRestoreAll: evt.ForceRestoreAll ?? false);
                    Interlocked.Exchange(ref _forceNextKeyframe, 1);
                    var tel = _mobileViewport.GetLastTelemetry(winId);
                    SendExt("adapt_state", new AdaptStateExt
                    {
                        PinId = null,
                        BundleId = bundleId,
                        Profile = "generic",
                        UseVirtualDisplay = false,
                        RecommendedGesturePreset = "trackpad",
                        MobileStageFitActive = _mobileViewport.ActiveTargetWindowId != 0,
                        SupportsMobileStageFit = winId != FullDesktopWindowId,
                        AdaptStatus = winId == FullDesktopWindowId ? "full_desktop" : (tel?.Status ?? "snug_exact"),
                        ZoomSupported = tel?.ZoomSupported ?? MobileZoomBook.IsZoomable(bundleId),
                        RecommendedSplitFocus = tel?.RecommendedSplitFocus,
                        ActualWindowWidth = tel?.ActualWidth,
                        ActualWindowHeight = tel?.ActualHeight,
                        AdaptReason = tel?.ReasonText
                    });
                }
                else
                {
                    SendExt("adapt_state", new AdaptStateExt
                    {
                        PinId = null,
                        BundleId = string.Empty,
                        Profile = "generic",
                        UseVirtualDisplay = false,
                        RecommendedGesturePreset = "trackpad",
                        MobileStageFitActive = false,
                        SupportsMobileStageFit = false,
                        AdaptStatus = "read_only_mode",
                        ZoomSupported = false,
                        RecommendedSplitFocus = "right_chat",
                        AdaptReason = "只读观看模式：未移动桌面原窗口，可在手机端使用局部聚焦查看"
                    });
                }
                break;

            case "key":
                lock (_targetGate)
                {
                    if (evt.KeyCode is not uint code || (evt.WindowId is > 0 && evt.WindowId != _activeTargetWindowId)) break;
                    if (evt.IsDown == false)
                    {
                        ReleaseKeyLocked(code);
                        break;
                    }
                    if (!_settings.Current.AllowRemoteControl || !TryResolveActiveTargetHwnd(evt.WindowId, out var hwnd)) break;
                    var mods = evt.Modifiers ?? 0;
                    // Windows maps both Command and Control to VK_CONTROL.
                    mods = (mods & 7u) | ((mods & 8u) != 0 ? 2u : 0u);
                    if (_heldKeys.TryGetValue(code, out var previous) && previous != mods) ReleaseKeyLocked(code);
                    if (WinMediaBridge.dp_win_inject_key(hwnd, code, 1, evt.IsRepeat == true ? 1 : 0,
                            mods & ~HeldModifiers()) == 0) _heldKeys[code] = mods;
                }
                break;

            case "text_commit":
                lock (_targetGate)
                {
                    if (!_settings.Current.AllowRemoteControl || string.IsNullOrEmpty(evt.Text) ||
                        !TryResolveActiveTargetHwnd(evt.WindowId, out var targetHwnd)) break;
                    var ptr = Marshal.StringToCoTaskMemUTF8(evt.Text);
                    try { WinMediaBridge.dp_win_inject_text(targetHwnd, ptr); }
                    finally { Marshal.FreeCoTaskMem(ptr); }
                }
                break;

            case "clipboard_sync":
                if (evt.ClipKind == 0 && !string.IsNullOrEmpty(evt.Text))
                {
                    System.Windows.Application.Current?.Dispatcher.BeginInvoke(() =>
                    {
                        try { System.Windows.Clipboard.SetText(evt.Text); } catch { }
                    });
                }
                break;

            case "dingpin_ext":
                HandleDingPinExtension(evt.Kind ?? string.Empty, evt.PayloadJson ?? "{}");
                break;
        }
    }

    private string _pendingCloudUrl = string.Empty;
    private string _pendingCloudBearerToken = string.Empty;

    public void ApplyCloudAuthContext(string cloudUrl, string accessToken)
    {
        _pendingCloudUrl = cloudUrl ?? string.Empty;
        _pendingCloudBearerToken = accessToken ?? string.Empty;
        _bridge?.ApplyRuntimeRelayAuth(_pendingCloudRelayToken, _pendingCloudUrl, _pendingCloudBearerToken, clearAll: string.IsNullOrEmpty(cloudUrl) && string.IsNullOrEmpty(accessToken));
    }

    public void ApplyCloudNetworkConfig(CloudNetworkConfig net)
    {
        _bridge?.ApplyRuntimeNetworkConfig(net);
    }

    public void ClearAllCloudRuntimeAuth()
    {
        _pendingCloudRelayToken = null;
        _pendingCloudUrl = string.Empty;
        _pendingCloudBearerToken = string.Empty;
        _bridge?.ApplyRuntimeRelayAuth(null, clearAll: true);
    }

    public void ApplyCloudRelayAuth(RelayTokenResponse? token)
    {
        _pendingCloudRelayToken = token;
        // Core supervisor rotates the shared `iroh::Endpoint` in-place (or defers until the active
        // session ends) without firing `/v1/unregister` or restarting the LAN listener.
        _bridge?.ApplyRuntimeRelayAuth(token, _pendingCloudUrl, _pendingCloudBearerToken, clearRelay: token is null);
    }

    private long _previewStarted;
    private void ShareWindowPreviews(IncomingDingPinExt request)
    {
        var bundle = request.BundleId;
        if (string.IsNullOrWhiteSpace(bundle) || !Guid.TryParse(request.RequestId, out _) ||
            request.PreviewTargets is not { Length: > 0 and <= 12 } targets) return;
        lock (_targetGate)
        {
            var generation = _targetRequest;
            bool Active() => generation == _targetRequest && IsClientConnected && _settings.Current.AllowRemoteControl &&
                _activeTargetWindowId is not (0 or FullDesktopWindowId) && bundle.Equals(_activeTargetBundleId, StringComparison.OrdinalIgnoreCase);
            if (!Active() || Environment.TickCount64 - _previewStarted < 500) return;
            _previewStarted = Environment.TickCount64;
            _ = Task.Run(() =>
            {
                var buffer = new byte[4]; // Native capture requires a non-null buffer to report the required size.
                foreach (var target in targets)
                {
                    if (target == null || target.Pid == 0) continue;
                    lock (_targetGate) { if (!Active()) return; }
                    var image = CaptureWindowPreviewBase64(target.WindowId, target.Pid, bundle, ref buffer);
                    if (image == null) continue;
                    lock (_targetGate)
                    {
                        if (!Active()) return;
                        SendExt("workspace_preview", new { requestId = request.RequestId, bundleId = bundle,
                            windowId = target.WindowId, pid = target.Pid, imageBase64 = image });
                    }
                }
            });
        }
    }

    private static string? CaptureWindowPreviewBase64(uint id, uint pid, string bundle, ref byte[] buffer)
    {
        try
        {
            if (!HostAppLibraryCatalog.MatchesWindow(id, pid, bundle) || SafeIsSecureDesktopActive()) return null;
            ulong hash = 0;
            if (WinMediaBridge.CaptureWindow(id, ref buffer, out var w, out var h, ref hash) != 0 || w <= 0 || h <= 0 ||
                !HostAppLibraryCatalog.MatchesWindow(id, pid, bundle)) return null;
            var image = EncodeScaledBgraToJpegBase64(buffer, w, h, Math.Clamp((int)(240.0 * w / h), 1, 320));
            return image.Length < 60000 ? image : null;
        }
        catch { return null; }
    }

    private static unsafe void DrawFrame(byte[] bgra, int srcW, int srcH, System.Drawing.Bitmap destination)
    {
        if (srcW <= 0 || srcH <= 0 || (long)srcW * srcH > bgra.Length / 4) throw new ArgumentOutOfRangeException();
        fixed (byte* pixels = bgra)
        {
            using var source = new System.Drawing.Bitmap(srcW, srcH, srcW * 4, System.Drawing.Imaging.PixelFormat.Format32bppRgb, (IntPtr)pixels);
            using var g = System.Drawing.Graphics.FromImage(destination);
            g.InterpolationMode = System.Drawing.Drawing2D.InterpolationMode.Bilinear;
            g.DrawImage(source, 0, 0, destination.Width, destination.Height);
        }
    }

    private static System.Drawing.Bitmap ScaleFrame(byte[] bgra, int srcW, int srcH, int maxWidth)
    {
        if (srcW <= 0 || srcH <= 0 || (long)srcW * srcH > bgra.Length / 4) throw new ArgumentOutOfRangeException();
        var scale = Math.Min(1.0, Math.Min((double)maxWidth / srcW, maxWidth * 2.0 / srcH));
        var dstW = Math.Max(1, (int)Math.Round(srcW * scale));
        var dstH = Math.Max(1, (int)Math.Round(srcH * scale));
        var destination = new System.Drawing.Bitmap(dstW, dstH);
        try
        {
            DrawFrame(bgra, srcW, srcH, destination);
            return destination;
        }
        catch
        {
            destination.Dispose();
            throw;
        }
    }

    private static string EncodeScaledBgraToJpegBase64(byte[] bgra, int srcW, int srcH, int maxWidth)
    {
        using var dstBmp = ScaleFrame(bgra, srcW, srcH, maxWidth);
        using var ms = new MemoryStream();
        if (JpegCodec.Value is { } codec)
        {
            using var encParams = new System.Drawing.Imaging.EncoderParameters(1);
            encParams.Param[0] = new System.Drawing.Imaging.EncoderParameter(System.Drawing.Imaging.Encoder.Quality, 55L);
            dstBmp.Save(ms, codec, encParams);
        }
        else
        {
            dstBmp.Save(ms, System.Drawing.Imaging.ImageFormat.Jpeg);
        }
        return Convert.ToBase64String(ms.GetBuffer(), 0, (int)ms.Length);
    }

    private void HandleDingPinExtension(string kind, string payloadJson)
    {
        IncomingDingPinExt? incoming = null;
        try { incoming = JsonSerializer.Deserialize<IncomingDingPinExt>(payloadJson); } catch { }

        switch (kind)
        {
            case "watch_request_snapshot":
                PushPinsSnapshot();
                PushAgentHooksFeed();
                PushPrivacyState();
                PushHostAppList(includeInstalled: true);
                break;

            case "request_agent_hooks_feed":
                PushAgentHooksFeed();
                break;

            case "agent_voice_reply":
                if (_agentHooks != null)
                {
                    try
                    {
                        var reply = JsonSerializer.Deserialize<AgentVoiceReplyExt>(payloadJson);
                        if (reply != null)
                        {
                            _agentHooks.ReceiveMobileVoiceDraftReply(reply, _settings.Current.AllowRemoteControl);
                            PushAgentHooksFeed();
                        }
                    }
                    catch { }
                }
                break;

            case "workspace_previews":
                if (incoming != null) ShareWindowPreviews(incoming);
                break;

            case "request_app_library":
                PushHostAppList(incoming?.IncludeInstalled ?? true);
                break;

            case "workspace_close_window":
            case "app_library_action":
                if (_settings.Current.AllowRemoteControl && incoming?.Action is int extAct &&
                    (kind != "workspace_close_window" || extAct == 2))
                {
                    var bid = incoming.BundleId ?? string.Empty;
                    var pid = incoming.Pid ?? 0;
                    var windowId = incoming.WindowId ?? 0;
                    PerformLibraryAction(extAct, bid, pid, windowId);
                }
                break;

            case "privacy_toggle":
                if (_settings.Current.AllowRemoteControl)
                {
                    SetPrivacyCurtain(incoming?.Enabled ?? !IsPrivacyCurtainActive, incoming?.LockOnExit);
                }
                break;

            case "keep_awake_toggle":
                if (_settings.Current.AllowRemoteControl)
                {
                    SetKeepAwake(incoming?.Enabled ?? !_settings.Current.KeepAwake);
                }
                break;

            case "restore_all_windows":
                if (_settings.Current.AllowRemoteControl)
                {
                    _mobileViewport.RestoreAllNow();
                }
                break;

            case "send_sas":
                if (_settings.Current.AllowRemoteControl)
                {
                    try { WinMediaBridge.dp_win_send_sas(); } catch { }
                }
                break;
        }
    }

    private void PerformLibraryAction(int action, string bundleId, uint pid, uint windowId)
    {
        // Validate against the live stream before dispatch, not a subsequently reconnected client.
        if (action == 2)
        {
            lock (_targetGate)
            {
                if (!IsClientConnected || !_settings.Current.AllowRemoteControl ||
                    _activeTargetWindowId is 0 or FullDesktopWindowId || string.IsNullOrEmpty(bundleId) ||
                    !bundleId.Equals(_activeTargetBundleId, StringComparison.OrdinalIgnoreCase)) return;
                // CLOSE_WINDOW only posts WM_CLOSE; the application owns any save prompt.
                _ = _appLibrary.PerformActionAsync(action, bundleId, pid, windowId);
            }
        }
        _ = Task.Run(async () =>
        {
            if (action != 2) await _appLibrary.PerformActionAsync(action, bundleId, pid, windowId).ConfigureAwait(false);
            await Task.Delay(320).ConfigureAwait(false);
            PushHostAppList(includeInstalled: true);
        });
    }

    private void StartStreamingTarget(uint wireWindowId, string? bundleId, string targetName)
    {
        if (!_acceptingClients || _paused || !IsClientConnected) return;
        StopStreamingLocked();
        _mobileViewport.ResumeWindow(wireWindowId);
        _activeTargetWindowId = wireWindowId;
        _metricsStart = Stopwatch.GetTimestamp();
        _captured = _encoded = _encoderRebuilds = _keyframesSent = 0;
        _encodeTicks = 0;
        _highRefreshBlockedUntil = 0;
        _activeTargetBundleId = bundleId;
        _activeTargetName = targetName;
        StateChanged?.Invoke();
        _lastCongestionIdrAt = 0;
        _relayRampStartedAt = IsRelayLink ? Environment.TickCount64 : 0;
        RecomputeAdaptiveStreamTargets();
        Interlocked.Exchange(ref _forceNextKeyframe, 1);
        PushTopology(wireWindowId, bundleId);

        var source = _streamCts = new CancellationTokenSource();
        _ = Task.Run(() =>
        {
            try
            {
                if (!source.IsCancellationRequested) StreamVideoLoop(wireWindowId, bundleId, source.Token);
            }
            catch (Exception ex)
            {
                Trace.TraceWarning("Remote capture stopped: {0}", ex.Message);
            }
            finally
            {
                lock (_targetGate)
                {
                    if (ReferenceEquals(_streamCts, source))
                    {
                        StopStreamingLocked();
                        SendExt("capture_state", new { windowId = wireWindowId, state = "failed" });
                    }
                }
                source.Dispose();
            }
        });

        UpdateRemoteAudioLocked();
    }

    private void UpdateRemoteAudioLocked()
    {
        if (!_remoteAudioEnabled || _streamCts == null)
        {
            if (_pinnedAudioCb == null) return;
            try { WinMediaBridge.dp_win_audio_stop(); } catch { return; }
            _pinnedAudioCb = null;
            return;
        }
        if (_pinnedAudioCb != null) return;
        _pinnedAudioCb = (_, ch, sr, tsUs, dataPtr, len) =>
        {
            if (!_remoteAudioEnabled || len <= 0 || _bridge == null) return;
            var buf = new byte[len];
            Marshal.Copy(dataPtr, buf, 0, len);
            _bridge.SendAudioFrame(codec: 1, flags: 0, channels: ch, sampleRate: sr, timestampUs: tsUs, data: buf, length: len);
        };
        try
        {
            if (WinMediaBridge.dp_win_audio_start_loopback(_pinnedAudioCb, IntPtr.Zero) != 0) _pinnedAudioCb = null;
        }
        catch { _pinnedAudioCb = null; }
    }

    private void StopStreaming()
    {
        lock (_targetGate)
        {
            StopStreamingLocked();
            _highQuality = false;
            _lockedOriginal = false;
            _stableFps = false;
            _lastEncodedPixels = 0;
            _linkRttMs = 0;
        }
    }

    private uint HeldModifiers() => _heldKeys.Values.Aggregate(0u, (mask, value) => mask | value);

    private void ReleaseKeyLocked(uint code)
    {
        // Key-up never activates a window, including when the old HWND is already gone.
        if (_heldKeys.Remove(code, out var mods))
            WinMediaBridge.dp_win_inject_key(0, code, 0, 0, mods & ~HeldModifiers());
    }

    public void OnRemoteControlChanged()
    {
        lock (_targetGate)
        {
            if (!_settings.Current.AllowRemoteControl)
            {
                ReleaseRemoteInputLocked();
            }
        }
        StateChanged?.Invoke();
        PushPinsSnapshot();
    }

    private void ReleaseRemoteInputLocked()
    {
        // Release at the current desktop position even if the old target was closed.
        foreach (var button in _heldButtons)
        {
            var up = button switch { 1 => 0x0010u, 2 => 0x0040u, _ => 0x0004u };
            MouseEvent(up, 0, 0, 0, UIntPtr.Zero);
        }
        _heldButtons.Clear();
        foreach (var code in _heldKeys.Keys.ToArray()) ReleaseKeyLocked(code);
    }

    private void StopStreamingLocked()
    {
        ReleaseRemoteInputLocked();
        _inputSize = default;
        Interlocked.Increment(ref _targetRequest);
        _activeTargetWindowId = 0;
        _activeTargetBundleId = null;
        if (_activeTargetName != null)
        {
            _activeTargetName = null;
            StateChanged?.Invoke();
        }
        _relayRampStartedAt = 0;
        _streamCts?.Cancel();
        _streamCts = null;
        UpdateRemoteAudioLocked();
    }

    // The capture worker owns its encoder. Retiring a target never waits for a
    // native encode or destroys the succeeding worker's Media Foundation handle.
    private sealed class CaptureEncoder : IDisposable
    {
        public IntPtr Handle;
        public int Width, Height;
        public void Dispose()
        {
            var handle = Interlocked.Exchange(ref Handle, IntPtr.Zero);
            if (handle != IntPtr.Zero) WinMediaBridge.dp_win_encoder_destroy(handle);
        }
    }

    private bool IsRelayLink => _linkMode is "wan_relay" or "relay";

    private void RecomputeAdaptiveStreamTargets()
    {
        lock (_rateLock)
        {
            var reqFps = Math.Clamp(_requestedFps, 15, _linkMode == "lan" ? 120 : 60);
            var reqBitrate = Math.Clamp(_requestedBitrateKbps, 600, _linkMode == "lan" ? 32000 : 10000);

            int capFps = reqFps;
            int capBitrate = reqBitrate;
            if (_linkMode == "lan")
            {
                var now = Environment.TickCount64;
                var budget = _lanBudget.Update(_linkRttMs, _congestionStepDownLevel > 0, now);
                capBitrate = Math.Min(capBitrate, budget.Kbps);
                capFps = Math.Min(capFps, now < Interlocked.Read(ref _highRefreshBlockedUntil) ? 60 : budget.Fps);
            }
            else if (IsRelayLink)
            {
                var relay = _relayBudget.Update(_linkRttMs);
                capBitrate = Math.Min(capBitrate, relay.Kbps);
                capFps = Math.Min(capFps, relay.Fps);
                var rampStart = Interlocked.Read(ref _relayRampStartedAt);
                if (rampStart != 0 && Environment.TickCount64 - rampStart < 800)
                {
                    capBitrate = Math.Min(capBitrate, 2200);
                    capFps = Math.Min(capFps, 30);
                }
            }
            else if (_linkMode is "wan_direct" or "wan_p2p" or "p2p")
            {
                capBitrate = Math.Min(capBitrate, _linkRttMs > 120 ? 3200 : 7500);
                capFps = Math.Min(capFps, _linkRttMs > 120 ? 30 : 60);
            }

            if (_congestionStepDownLevel > 0 && Environment.TickCount64 < _congestionPenaltyUntilTickMs)
            {
                var scale = _congestionStepDownLevel switch { 3 => 0.40, 2 => 0.58, _ => 0.78 };
                var fps = _congestionStepDownLevel switch { 3 => 18, 2 => 24, _ => 30 };
                capBitrate = Math.Max(600, (int)Math.Round(capBitrate * scale));
                capFps = Math.Min(capFps, _linkMode == "lan" ? (_congestionStepDownLevel > 1 ? 45 : 60) : fps);
            }

            var pixels = _lastEncodedPixels;
            if (_lockedOriginal && !_linkMode.Equals("lan", StringComparison.OrdinalIgnoreCase) && pixels > 0)
            {
                // Trade frame rate down to 1 fps before losing spatial detail under Locked Original.
                var detailFps = Math.Max(1, (int)(capBitrate * 1000.0 / (pixels * 0.08)));
                capFps = Math.Min(capFps, detailFps);
            }

            _targetFps = Math.Clamp(capFps, _lockedOriginal ? 1 : 15, 120);
            _targetBitrateKbps = Math.Clamp(capBitrate, 600, 32000);
        }
    }

    private void StreamVideoLoop(uint wireWindowId, string? bundleId, CancellationToken ct)
    {
        using var encoder = new CaptureEncoder();
        var streamStartedAt = Environment.TickCount64;
        long nextBudgetUpdate = 0;
        var highRefresh = new HighRefreshGuard();
        var outputWatchdog = new EncoderOutputWatchdog();
        var bgra = new byte[3840 * 2160 * 4];
        var annexB = new byte[4 * 1024 * 1024];
        ulong lastSentHash = 0;
        ulong bgraBufferHash = 0;
        uint bgraBufferWireId = uint.MaxValue;
        bool hasSentFrame = false;
        int appliedBitrateKbps = 0;
        var sourceHwnd = wireWindowId == FullDesktopWindowId ? 0UL : ResolveHwndFromWireId(wireWindowId);
        var lastMotionMs = streamStartedAt;
        long captureErrorSince = 0;
        bool recovering = false;
        int appliedFps = 0;
        var scaler = new RemoteFrameScaler();
        var stillRefiner = new StillFrameRefiner();
        var nextFrame = Stopwatch.GetTimestamp();
        int sourceWidth = 0, sourceHeight = 0;

        while (!ct.IsCancellationRequested && _bridge != null && IsClientConnected)
        {
            // Count capture and encode time against this interval, including idle samples.
            var now = Stopwatch.GetTimestamp();
            if (nextFrame > now && ct.WaitHandle.WaitOne((int)Math.Ceiling((nextFrame - now) * 1000.0 / Stopwatch.Frequency))) break;
            var rampStart = Interlocked.Read(ref _relayRampStartedAt);
            if (rampStart != 0 && Environment.TickCount64 - rampStart >= 800 &&
                Interlocked.CompareExchange(ref _relayRampStartedAt, 0, rampStart) == rampStart)
            {
                RecomputeAdaptiveStreamTargets();
            }
            if (_congestionStepDownLevel > 0 && Environment.TickCount64 >= _congestionPenaltyUntilTickMs)
            {
                _congestionStepDownLevel--;
                if (_congestionStepDownLevel > 0)
                {
                    _congestionPenaltyUntilTickMs = Environment.TickCount64 + (IsRelayLink ? 8000 : 4000);
                }
                RecomputeAdaptiveStreamTargets();
                UpdateHostDiagState();
            }

            if (_linkMode == "lan" && Environment.TickCount64 >= nextBudgetUpdate)
            {
                RecomputeAdaptiveStreamTargets();
                nextBudgetUpdate = Environment.TickCount64 + 250;
            }
            var desiredFps = _targetFps;
            var interval = Stopwatch.Frequency / desiredFps;
            now = Stopwatch.GetTimestamp();
            nextFrame = (now - nextFrame >= interval ? now : nextFrame) + interval;

            int w, h;
            ulong hash = bgraBufferWireId == wireWindowId ? bgraBufferHash : 0;
            int rc;
            if (wireWindowId == FullDesktopWindowId)
            {
                rc = WinMediaBridge.dp_win_capture_desktop_bgra(bgra, bgra.Length, out w, out h, ref hash);
            }
            else
            {
                var hwnd = sourceHwnd;
                if (hwnd == 0 || !IsWindow(new IntPtr(unchecked((long)hwnd))))
                {
                    lock (_targetGate)
                    {
                        if (!ct.IsCancellationRequested)
                        {
                            StopStreamingLocked();
                            SendExt("session_target_unavailable", new { windowId = wireWindowId, closed = true });
                            UpdateHostDiagState();
                        }
                    }
                    return;
                }
                rc = WinMediaBridge.dp_win_capture_window_bgra(hwnd, bgra, bgra.Length, out w, out h, ref hash);
            }

            if (ct.IsCancellationRequested) break;
            if (rc == WinMediaBridge.DP_CAPTURE_UNCHANGED && bgraBufferHash != 0 && bgraBufferWireId == wireWindowId)
            {
                hash = bgraBufferHash;
            }
            else if (rc == 0)
            {
                bgraBufferHash = hash;
                bgraBufferWireId = wireWindowId;
            }

            if (rc < 0)
            {
                if (captureErrorSince == 0) captureErrorSince = Environment.TickCount64;
                if (Environment.TickCount64 - captureErrorSince >= 8000) return;
                if (!recovering && Environment.TickCount64 - captureErrorSince >= 1000)
                {
                    lock (_targetGate)
                    {
                        if (ct.IsCancellationRequested) break;
                        SendExt("capture_state", new { windowId = wireWindowId, state = "recovering" });
                        recovering = true;
                        stillRefiner.Reset();
                        Interlocked.Exchange(ref _forceNextKeyframe, 1);
                    }
                }
            }
            else captureErrorSince = 0;

            if ((rc == 0 || rc == WinMediaBridge.DP_CAPTURE_UNCHANGED) && w >= 16 && h >= 16)
            {
                if (w != sourceWidth || h != sourceHeight)
                {
                    lock (_targetGate)
                    {
                        if (ct.IsCancellationRequested || wireWindowId != _activeTargetWindowId) break;
                        sourceWidth = w;
                        sourceHeight = h;
                        _inputSize = (w, h);
                        PushTopology(wireWindowId, bundleId);
                    }
                }
                var (evenW, evenH) = RemoteVideoPolicy.EncodeSize(w, h, _requestedLongEdge);
                var nowTickMs = Environment.TickCount64;
                var needKeyframeNow = Volatile.Read(ref _forceNextKeyframe) != 0;
                if (hash != lastSentHash || needKeyframeNow) lastMotionMs = nowTickMs;

                var unchanged = hasSentFrame && hash != 0 && hash == lastSentHash && !needKeyframeNow &&
                    encoder.Handle != IntPtr.Zero && encoder.Width == evenW && encoder.Height == evenH;
                var refineDue = unchanged && stillRefiner.IsRoundDue(nowTickMs, congested: _congestionStepDownLevel > 0);

                if (unchanged && !refineDue)
                {
                    if (nowTickMs - Math.Max(lastMotionMs, Interlocked.Read(ref _lastInteractionMs)) > 2000)
                        nextFrame = Math.Max(nextFrame, now + Stopwatch.Frequency / 10);
                    continue;
                }

                // Do not advance lastSentHash when deferring: the next capture can be
                // UNCHANGED and must still encode the final image once the queue drains.
                (bool ShouldDefer, int MaxKbps) budget;
                lock (_targetGate)
                {
                    if (ct.IsCancellationRequested) break;
                    if (!unchanged) _captured++;
                    budget = _bridge?.VideoEncodeBudget(wireWindowId) ?? default;
                    if (budget.ShouldDefer && hasSentFrame && !needKeyframeNow && !recovering &&
                        encoder.Handle != IntPtr.Zero && encoder.Width == evenW && encoder.Height == evenH && appliedFps == desiredFps)
                        continue;
                }
                var desiredBitrate = budget.MaxKbps > 0 ? Math.Min(_targetBitrateKbps, budget.MaxKbps) : _targetBitrateKbps;
                var pixels = scaler.Scale(bgra, w, h, evenW, evenH);
                var ptsUs = (ulong)(_ptsClock.Elapsed.TotalMilliseconds * 1000.0);
                int outLen = 0;
                int outIsKf = 0;
                int encRc = -1;

                if (ct.IsCancellationRequested) break;
                // Keep the Media Foundation encoder alive across dynamic FPS adjustments (pacing is driven by the
                // capture loop + dynamic bitrate). Only rebuild on dimension change or when entering/leaving >60fps.
                var encoderNominalFps = desiredFps > 60 ? desiredFps : 60;
                var rebuild = encoder.Handle == IntPtr.Zero || encoder.Width != evenW || encoder.Height != evenH ||
                    (desiredFps > 60 && appliedFps < desiredFps);
                if (!rebuild && appliedBitrateKbps != desiredBitrate)
                {
                    rebuild = WinMediaBridge.dp_win_encoder_set_bitrate(encoder.Handle, desiredBitrate) != 0;
                    if (!rebuild) appliedBitrateKbps = desiredBitrate;
                }
                if (rebuild)
                {
                    var hadEncoder = encoder.Handle != IntPtr.Zero;
                    encoder.Dispose();
                    encoder.Handle = WinMediaBridge.dp_win_encoder_create(evenW, evenH, encoderNominalFps, desiredBitrate);
                    encoder.Width = evenW;
                    encoder.Height = evenH;
                    appliedFps = encoderNominalFps;
                    appliedBitrateKbps = desiredBitrate;
                    if (hadEncoder) Interlocked.Increment(ref _encoderRebuilds);
                    outputWatchdog.Started(Environment.TickCount64);
                    stillRefiner.Reset();
                }
                int kf;
                lock (_targetGate)
                {
                    if (ct.IsCancellationRequested) break;
                    if (encoder.Handle == IntPtr.Zero)
                    {
                        if (desiredFps <= 60) return;
                        Interlocked.Exchange(ref _highRefreshBlockedUntil, long.MaxValue);
                        RecomputeAdaptiveStreamTargets();
                        continue;
                    }
                    if (_lastEncodedPixels != evenW * evenH)
                    {
                        _lastEncodedPixels = evenW * evenH;
                        if (_lockedOriginal) RecomputeAdaptiveStreamTargets();
                    }
                    kf = Interlocked.Exchange(ref _forceNextKeyframe, 0);
                }
                var encodingAt = Stopwatch.GetTimestamp();
                encRc = WinMediaBridge.dp_win_encoder_encode_bgra(
                    encoder.Handle, pixels, evenW, evenH, rebuild ? 1 : kf, ptsUs, annexB, annexB.Length, out outLen, out outIsKf);
                var done = Stopwatch.GetTimestamp();
                bool accepted;
                EncoderOutputAction outputAction;
                lock (_targetGate)
                {
                    if (ct.IsCancellationRequested || wireWindowId != _activeTargetWindowId) break;
                    if (highRefresh.ShouldBackOff(desiredFps, done - now > interval || encRc < 0))
                    {
                        Interlocked.Exchange(ref _highRefreshBlockedUntil, Environment.TickCount64 + 10000);
                        RecomputeAdaptiveStreamTargets();
                    }
                    if (encRc == 0 && outLen > 0)
                    {
                        _encoded++;
                        if (outIsKf != 0) _keyframesSent++;
                        _encodeTicks += done - encodingAt;
                    }
                    outputAction = outputWatchdog.Observe(encRc == 0 && outLen > 0, hasSentFrame, Environment.TickCount64);
                    accepted = encRc == 0 && outLen > 0 && _bridge?.SendVideoFrame(
                        codec: 1, flags: (byte)(outIsKf != 0 ? 1 : 0), windowId: wireWindowId,
                        timestampUs: ptsUs, width: (ushort)w, height: (ushort)h,
                        annexBData: annexB, length: outLen) == true;
                    if (!accepted && (outIsKf != 0 || encRc < 0)) Interlocked.Exchange(ref _forceNextKeyframe, 1);
                }
                if (outputAction == EncoderOutputAction.Failed) return;
                if (outputAction == EncoderOutputAction.Rebuild)
                {
                    encoder.Dispose();
                    lock (_targetGate)
                    {
                        if (ct.IsCancellationRequested) break;
                        if (!recovering)
                        {
                            SendExt("capture_state", new { windowId = wireWindowId, state = "recovering" });
                            recovering = true;
                        }
                        Interlocked.Exchange(ref _forceNextKeyframe, 1);
                    }
                    continue;
                }
                if (accepted)
                {
                    if (!hasSentFrame || recovering)
                    {
                        lock (_targetGate)
                        {
                            if (ct.IsCancellationRequested) break;
                            SendExt("capture_state", new { windowId = wireWindowId, state = "streaming" });
                            recovering = false;
                        }
                    }
                    if (!hasSentFrame)
                    {
                        Trace.TraceInformation(
                            "First video packet queued window={0} elapsed_ms={1} keyframe={2} bytes={3}",
                            wireWindowId, Environment.TickCount64 - streamStartedAt, outIsKf != 0, outLen);
                    }
                    if (unchanged && refineDue && outIsKf == 0)
                    {
                        stillRefiner.OnRefinementEncoded(nowTickMs, outLen, desiredFps);
                    }
                    else
                    {
                        stillRefiner.OnMotionFrame(nowTickMs);
                    }
                    lastSentHash = hash;
                    hasSentFrame = true;
                }
            }
        }
    }

    private bool TryResolveActiveTargetHwnd(uint? explicitWindowId, out ulong hwnd)
    {
        hwnd = 0;
        if (_paused || !_acceptingClients || !IsClientConnected) return false;
        var active = _activeTargetWindowId;
        if (active == 0 || (explicitWindowId.GetValueOrDefault() != 0 && explicitWindowId != active)) return false;
        if (active == FullDesktopWindowId) return true;
        hwnd = ResolveHwndFromWireId(active);
        return hwnd != 0 && IsWindow(new IntPtr(unchecked((long)hwnd)));
    }

    private static ulong ResolveHwndFromWireId(uint wireWid) => wireWid;

    private void PushTopology(uint wireWindowId, string? bundleId)
    {
        var items = new List<WindowTopologyDto>
        {
            new()
            {
                WindowId = wireWindowId,
                BundleId = bundleId ?? string.Empty,
                ParentWindowId = 0,
                Kind = 0,
                Width = _inputSize.Width > 0 ? _inputSize.Width : 1280,
                Height = _inputSize.Height > 0 ? _inputSize.Height : 800,
                Title = wireWindowId == FullDesktopWindowId
                    ? L10nService.Instance.Get("picker.tab.displays", "Full Desktop")
                    : string.Empty
            }
        };
        _bridge?.SendWindowTopologyJson(JsonSerializer.Serialize(items));
    }

    private void PushPinsSnapshot()
    {
        if (!IsClientConnected || _bridge == null) return;
        SendExt("watch_pins_snapshot", new WatchPinsSnapshotExt
        {
            AllowControl = _settings.Current.AllowRemoteControl,
            Pins = new List<object>(),
            HostScreenLocked = SafeIsSecureDesktopActive(),
            KeepAwakeActive = _settings.Current.KeepAwake
        });
    }

    private void PushAgentHooksFeed()
    {
        if (!IsClientConnected || _bridge == null || _agentHooks == null) return;
        _ = _agentHooks.ReconcileStaleWorkingSessions(notify: false);
        var items = _agentHooks.GetSessionsSnapshot()
            .Take(24)
            .Select(s => new AgentHookSessionWireDto
            {
                SessionId = s.SessionId,
                Agent = s.Agent.CliIdentifier(),
                AgentName = s.Agent.DisplayName(),
                ProjectName = s.ProjectName,
                SessionTitle = s.SessionTitle,
                Cwd = s.Cwd,
                Phase = s.Phase switch
                {
                    AgentHookPhase.Working => "working",
                    AgentHookPhase.NeedsAttention => "needs_attention",
                    AgentHookPhase.Completed => "completed",
                    AgentHookPhase.Failed => "failed",
                    _ => "idle"
                },
                Headline = s.Headline,
                Detail = s.Detail,
                MarkdownBody = s.EffectiveMarkdown,
                UpdatedAtMs = new DateTimeOffset(s.UpdatedAtUtc).ToUnixTimeMilliseconds()
            })
            .ToList();
        SendExt("agent_hooks_feed", new AgentHooksFeedExt { Sessions = items });
    }

    private void NotifyMobileAgentAlert(AgentHookEvent ev)
    {
        if (!IsClientConnected || _bridge == null) return;
        var title = !string.IsNullOrWhiteSpace(ev.ProjectName) && ev.ProjectName != ev.Agent.DisplayName()
            ? $"{ev.Agent.DisplayName()} · {ev.ProjectName}"
            : ev.Agent.DisplayName();
        var body = AgentHookNormalizer.FormatMarkdownForNotification(ev.MarkdownText, 2400);
        _bridge.SendNotification(
            "app.tally.agent",
            title,
            ev.Headline,
            string.IsNullOrEmpty(body) ? ev.Headline : body,
            ev.TimestampMs);
    }

    private static bool SafeIsSecureDesktopActive()
    {
        try { return WinMediaBridge.dp_win_is_secure_desktop_active() != 0; }
        catch { return false; }
    }

    private void PushHostAppList(bool includeInstalled)
    {
        if (_bridge == null || !IsClientConnected) return;
        if (includeInstalled)
        {
            Interlocked.Exchange(ref _appListPushPendingInclude, 1);
        }
        if (Interlocked.CompareExchange(ref _appListPushRunning, 1, 0) != 0)
        {
            return;
        }

        _ = Task.Run(() =>
        {
            try
            {
                while (_bridge != null && IsClientConnected)
                {
                    var wantInstalled = Interlocked.Exchange(ref _appListPushPendingInclude, 0) == 1 || includeInstalled;
                    var apps = _appLibrary.BuildAppList(wantInstalled);
                    _bridge?.SendAppListJson(JsonSerializer.Serialize(apps));
                    if (Interlocked.CompareExchange(ref _appListPushPendingInclude, 0, 0) == 0)
                    {
                        break;
                    }
                }
            }
            catch { }
            finally
            {
                Interlocked.Exchange(ref _appListPushRunning, 0);
                if (Interlocked.Exchange(ref _appListPushPendingInclude, 0) == 1 && _bridge != null && IsClientConnected)
                {
                    PushHostAppList(includeInstalled: true);
                }
            }
        });
    }

    private async Task StartRequestedTargetAsync(string? bundleId, uint? windowId)
    {
        long request;
        lock (_targetGate)
        {
            if (windowId.GetValueOrDefault() != 0 && windowId == _activeTargetWindowId &&
                string.Equals(bundleId, _activeTargetBundleId, StringComparison.OrdinalIgnoreCase) &&
                _streamCts != null)
            {
                PushTopology(_activeTargetWindowId, bundleId);
                Interlocked.Exchange(ref _forceNextKeyframe, 1);
                return;
            }
            StopStreamingLocked();
            request = _targetRequest;
        }
        try
        {
            for (var attempt = 0; attempt < 15; attempt++)
            {
                if (request != Interlocked.Read(ref _targetRequest) || !IsClientConnected) return;
                var (target, name) = ResolveSessionTarget(bundleId, windowId);
                if (target != 0)
                {
                    lock (_targetGate)
                    {
                        if (request != _targetRequest || !IsClientConnected) return;
                        StartStreamingTarget(target, bundleId, name);
                        UpdateHostDiagState();
                    }
                    return;
                }
                await Task.Delay(150).ConfigureAwait(false);
            }
        }
        catch (Exception ex)
        {
            Trace.TraceWarning("Could not resolve remote window: {0}", ex.Message);
        }
        lock (_targetGate)
        {
            if (request == _targetRequest && IsClientConnected)
                SendExt("session_target_unavailable", new { bundleId, windowId });
        }
    }

    private (uint Id, string Name) ResolveSessionTarget(string? bundleId, uint? windowId)
    {
        if (bundleId == FullDesktopBundleId)
            return windowId.GetValueOrDefault() is 0 or FullDesktopWindowId ? (FullDesktopWindowId, FullDesktopBundleId) : (0, "");

        bool MatchesBundle(string candidate) => string.IsNullOrWhiteSpace(bundleId)
            ? windowId.GetValueOrDefault() != 0
            : candidate.Equals(bundleId, StringComparison.OrdinalIgnoreCase);
        var candidates = _appLibrary.BuildAppList(includeInstalled: false)
            .Where(app => MatchesBundle(app.BundleId))
            .SelectMany(app => app.Windows.Select(window => (Id: window.WindowId, Name: app.Name)));

        return candidates.FirstOrDefault(t => t.Id != 0 && t.Id != FullDesktopWindowId &&
            (windowId.GetValueOrDefault() == 0 || windowId == t.Id) &&
            IsWindow(new IntPtr(unchecked((long)ResolveHwndFromWireId(t.Id)))), (Id: 0u, Name: ""));
    }

    private (ulong Hwnd, string BundleId) ResolveTargetWindowForViewport(uint wireId)
    {
        if (wireId == 0 || wireId == FullDesktopWindowId) return (0, string.Empty);
        var running = _appLibrary.BuildAppList(includeInstalled: false);
        foreach (var app in running)
        {
            if (app.Windows.Any(w => w.WindowId == wireId))
            {
                return (wireId, app.BundleId);
            }
        }
        return (wireId, string.Empty);
    }

    public void UpdateHostDiagState()
    {
        _bridge?.UpdateHostDiagState(
            activeStreams: _streamCts != null ? 1u : 0u,
            targetFps: (uint)Math.Clamp(_targetFps, 1, 120),
            dynamicResEnabled: true,
            hasScreenPermission: true,
            hasInputPermission: true);
    }

    public bool StartActiveLinkDiagnosis(Action<string> onProgress, Action<string> onResult)
    {
        UpdateHostDiagState();
        return _bridge?.DiagnoseActiveSession(onProgress, onResult) ?? false;
    }

    public bool StartTargetLinkDiagnosis(string target, string pin, Action<string> onProgress, Action<string> onResult)
    {
        if (_bridge == null || !_bridge.IsNativeAvailable) return false;
        return _bridge.DiagnoseTarget(target, 39481, pin, onProgress, onResult);
    }

    public void CancelLinkDiagnosis() => _bridge?.CancelDiagnosis();

    private void PushPrivacyState()
    {
        if (!IsClientConnected || _bridge == null) return;
        SendExt("privacy_state", new PrivacyStateExt
        {
            PrivacyEnabled = IsPrivacyCurtainActive,
            LockOnExit = _settings.Current.PrivacyLockOnExit,
            Message = IsPrivacyCurtainActive
                ? L10nService.Instance.Get("settings.remote.privacy_active_banner")
                : string.Empty
        });
    }

    private void SendExt<T>(string kind, T payload)
    {
        _bridge?.SendDingPinExt(kind, JsonSerializer.Serialize(payload));
    }

    private static string DetectBestLanIpv4()
    {
        try
        {
            foreach (var ni in NetworkInterface.GetAllNetworkInterfaces())
            {
                if (ni.OperationalStatus != OperationalStatus.Up ||
                    ni.NetworkInterfaceType is NetworkInterfaceType.Loopback or NetworkInterfaceType.Tunnel ||
                    ni.Name.StartsWith("Tailscale", StringComparison.OrdinalIgnoreCase))
                    continue;
                foreach (var ua in ni.GetIPProperties().UnicastAddresses)
                {
                    if (ua.Address.AddressFamily == AddressFamily.InterNetwork)
                    {
                        var ip = ua.Address.ToString();
                        var bytes = ua.Address.GetAddressBytes();
                        if (!ip.StartsWith("127.") && !ip.StartsWith("169.254.") &&
                            !(bytes[0] == 100 && (bytes[1] & 0xC0) == 64))
                        {
                            return ip;
                        }
                    }
                }
            }
        }
        catch { }
        return string.Empty;
    }

    public void Dispose()
    {
        if (_agentHooks != null)
        {
            _agentHooks.SessionsChanged -= PushAgentHooksFeed;
            _agentHooks.MobileAlertTriggered -= NotifyMobileAgentAlert;
        }
        UnsubscribeNetworkChangeEvents();
        StopHost();
        _bridge?.Dispose();
    }

    private void SubscribeNetworkChangeEvents()
    {
        if (_networkMonitorSubscribed) return;
        NetworkChange.NetworkAddressChanged += OnSystemNetworkAddressChanged;
        NetworkChange.NetworkAvailabilityChanged += OnSystemNetworkAvailabilityChanged;
        _networkMonitorSubscribed = true;
    }

    private void UnsubscribeNetworkChangeEvents()
    {
        if (!_networkMonitorSubscribed) return;
        NetworkChange.NetworkAddressChanged -= OnSystemNetworkAddressChanged;
        NetworkChange.NetworkAvailabilityChanged -= OnSystemNetworkAvailabilityChanged;
        _networkMonitorSubscribed = false;
    }

    private void OnSystemNetworkAddressChanged(object? sender, EventArgs e)
        => HandleSystemNetworkChanged();

    private void OnSystemNetworkAvailabilityChanged(object? sender, NetworkAvailabilityEventArgs e)
        => HandleSystemNetworkChanged();

    private void HandleSystemNetworkChanged()
    {
        if (!IsRunning) return;
        var now = Environment.TickCount64;
        var prev = Interlocked.Read(ref _lastNetworkNotifyTickMs);
        if (now - prev < 500 || Interlocked.CompareExchange(ref _lastNetworkNotifyTickMs, now, prev) != prev)
        {
            return;
        }
        LanIp = DetectBestLanIpv4();
        _bridge?.NotifyNetworkChange();
        try { _identityPollTimer?.Change(3000, Timeout.Infinite); }
        catch (ObjectDisposedException) { }
        StateChanged?.Invoke();
    }

    private void RegisterTakeoverSignalListener()
    {
        if (ServicePathsAndConfig.IsRunningAsServiceProcess) return;
        UnregisterTakeoverSignalListener();
        try
        {
            _takeoverEvent = new EventWaitHandle(false, EventResetMode.ManualReset, ServicePathsAndConfig.TakeoverEventName);
            _takeoverWaitRegistration = ThreadPool.RegisterWaitForSingleObject(
                _takeoverEvent,
                static (state, timedOut) =>
                {
                    if (timedOut || state is not RemoteHostController ctrl) return;
                    var disp = System.Windows.Application.Current?.Dispatcher;
                    if (disp != null && !disp.HasShutdownStarted)
                    {
                        disp.BeginInvoke(() => ctrl.StopHost());
                    }
                    else
                    {
                        ctrl.StopHost();
                    }
                },
                this,
                Timeout.Infinite,
                executeOnlyOnce: true);
        }
        catch
        {
        }
    }

    private void UnregisterTakeoverSignalListener()
    {
        try { _takeoverWaitRegistration?.Unregister(null); } catch { }
        _takeoverWaitRegistration = null;
        try { _takeoverEvent?.Dispose(); } catch { }
        _takeoverEvent = null;
    }
}
