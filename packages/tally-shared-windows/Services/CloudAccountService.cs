using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using DingPin.Windows.Models;

namespace DingPin.Windows.Services;

/// <summary>
/// Native Windows client for live <c>tally-cloud:password-v3</c>.
/// All HTTPS calls route through pinned TLS using optional custom CA strictly for configured origins.
/// Manages password auth, DPAPI token storage, Pro redeem-code activation, bound-host heartbeats,
/// and 35-second Pro hosted relay lease renewals.
/// </summary>
public sealed class CloudAccountService : IDisposable
{
    private const string AccessTokenKey = "tally_cloud_access_token";
    private const string CloudDeviceIdKey = "tally_cloud_device_id";
    private const string InstallationIdKey = "tally_cloud_installation_id";
    private const string UserProfileKey = "tally_cloud_user_profile";
    private const string CachedEntitlementKey = "tally_cloud_live_entitlement_v2";

    private static readonly Regex UsernameRegex = new("^[A-Za-z0-9_]{4,32}$", RegexOptions.Compiled);

    private readonly DpapiSecretStore _secrets;
    private readonly string _installationId;
    private readonly bool _enableHostSync;
    private readonly CloudHttpRequestHandler _httpHandler;

    private string _accessToken = string.Empty;
    private string _cloudDeviceId = string.Empty;
    private string _boundHostId = string.Empty;
    private string _activeRelayTicket = string.Empty;
    private CancellationTokenSource? _lifecycleCts;

    public CloudConfig Config { get; }
    public CloudUserProfile? User { get; private set; }
    public EntitlementPayload Entitlement { get; private set; } = EntitlementPayload.FreeFallback();
    public bool IsOfflineGrace { get; private set; }
    public string PlanExpiresAtText { get; private set; } = string.Empty;
    public string LatestBindingCode { get; private set; } = string.Empty;
    public RelayTokenResponse? RelayToken { get; private set; }
    public List<CloudDeviceItem> SyncedDevices { get; private set; } = new();
    public int MaxBoundHosts { get; private set; } = 1;
    public int ActiveHostCount { get; private set; }
    public string CurrentHostQuotaState { get; private set; } = "active";
    public HostQuotaExceededInfo? PendingHostQuotaExceeded { get; private set; }
    public List<CloudRedeemRecord> RedeemHistory { get; private set; } = new();

    public Func<CloudDeviceRegistration>? DeviceRegistrationProvider { get; set; }
    public Func<bool>? IsHostRunningProvider { get; set; }
    public event Action? StateChanged;
    public CloudNetworkConfig? LatestNetworkConfig { get; private set; }
    public event Action<RelayTokenResponse?>? RelayTokenUpdated;
    public event Action<CloudNetworkConfig>? CloudNetworkConfigUpdated;
    public event Action? CloudSessionCleared;
    public event Action<string, string>? CloudAuthContextUpdated;

    public bool EnableHostSync => _enableHostSync;
    public bool IsFeatureEnabled => Config.IsEnabled;
    public bool IsAuthenticated => User is not null && !string.IsNullOrEmpty(_accessToken);
    public bool RequiresLoginGate => IsFeatureEnabled && !IsAuthenticated;
    public bool IsPro => string.Equals(Entitlement.Plan, "pro", StringComparison.OrdinalIgnoreCase);
    public bool IsCurrentHostFrozen => string.Equals(CurrentHostQuotaState, "frozen_over_quota", StringComparison.OrdinalIgnoreCase);
    public int EffectiveMaxBoundHosts => Math.Max(1, Math.Max(MaxBoundHosts, Entitlement.Limits?.MaxSyncedHosts ?? 1));
    public string BoundHostId => _boundHostId;
    public string ManagedAiBaseUrl => IsFeatureEnabled ? $"{Config.NormalizedCloudUrl}/v1/tally/ai/v1" : string.Empty;
    public string CurrentAccessToken => _accessToken;

    public CloudAccountService(
        DpapiSecretStore secrets,
        CloudConfig? overrideConfig = null,
        bool enableHostSync = true,
        CloudHttpRequestHandler? httpHandler = null)
    {
        _secrets = secrets;
        _enableHostSync = enableHostSync;
        _httpHandler = httpHandler ?? PinnedCaCloudTransport.SendAsync;
        Config = overrideConfig ?? PinnedCaCloudTransport.LoadDefaultCloudConfig();
        _installationId = LoadOrCreateInstallationId();
        RestorePersistedSession();
    }

    private string LoadOrCreateInstallationId()
    {
        var saved = _secrets.GetSecret(InstallationIdKey);
        if (!string.IsNullOrWhiteSpace(saved)) return saved.Trim();
        var fresh = $"win-{Guid.NewGuid():N}";
        _secrets.SetSecret(InstallationIdKey, fresh);
        return fresh;
    }

    public void StartBackgroundLifecycle()
    {
        if (!IsFeatureEnabled) return;
        StopBackgroundLifecycle();
        var cts = new CancellationTokenSource();
        _lifecycleCts = cts;
        _ = Task.Run(() => RunLifecycleLoopAsync(cts.Token), cts.Token);
    }

    public void StopBackgroundLifecycle()
    {
        try { _lifecycleCts?.Cancel(); } catch { }
        _lifecycleCts?.Dispose();
        _lifecycleCts = null;
    }

    private async Task RunLifecycleLoopAsync(CancellationToken ct)
    {
        var tick = 0;
        while (!ct.IsCancellationRequested)
        {
            if (IsAuthenticated)
            {
                if (tick == 0 || tick % 10 == 0)
                {
                    await SyncAccountStateSilentlyAsync();
                }
                else if (_enableHostSync)
                {
                    await SendBoundHostHeartbeatIfBoundAsync();
                    await RefreshRelayLeaseSilentlyAsync();
                }
            }
            tick++;
            try { await Task.Delay(TimeSpan.FromSeconds(35), ct); }
            catch (OperationCanceledException) { break; }
        }
    }

    // --- Auth (`tally-cloud:password-v3`) ---

    public Task RegisterWithPasswordAsync(string username, string password, CancellationToken ct = default) =>
        AuthenticateAsync("/v1/auth/register", username, password, ct);

    public Task LoginWithPasswordAsync(string username, string password, CancellationToken ct = default) =>
        AuthenticateAsync("/v1/auth/login", username, password, ct);

    private async Task AuthenticateAsync(string path, string username, string password, CancellationToken ct)
    {
        EnsureConfigured();
        var cleanUser = (username ?? string.Empty).Trim();
        if (!UsernameRegex.IsMatch(cleanUser))
            throw new InvalidOperationException("用户名需为 4-32 位字母、数字或下划线。");
        var isRegister = path.EndsWith("/register", StringComparison.OrdinalIgnoreCase);
        if (isRegister)
        {
            if (string.IsNullOrEmpty(password) || password.Length < 6 || password.Length > 18)
                throw new InvalidOperationException("密码长度需为 6-18 位字符。");
        }
        else
        {
            if (string.IsNullOrEmpty(password) || password.Length < 6)
                throw new InvalidOperationException("密码长度至少 6 位字符。");
        }

        var appVer = DeviceRegistrationProvider?.Invoke().AppVersion ?? "1.0.2";
        var devName = DeviceRegistrationProvider?.Invoke().DeviceName ?? Environment.MachineName;
        var respRaw = await SendRawAsync("POST", path, new
        {
            username = cleanUser,
            password,
            client_id = "tally.windows",
            installation_id = _installationId,
            device_name = string.IsNullOrWhiteSpace(devName) ? Environment.MachineName : devName,
            app_version = string.IsNullOrWhiteSpace(appVer) ? "1.0.2" : appVer
        }, authenticated: false, extraHeaders: null, ct);

        using var doc = JsonDocument.Parse(respRaw);
        var root = doc.RootElement;
        var token = root.TryGetProperty("token", out var tokEl) ? (tokEl.GetString() ?? string.Empty) : string.Empty;
        var accountId = root.TryGetProperty("account_id", out var accEl) ? (accEl.GetString() ?? string.Empty) : string.Empty;
        var deviceId = root.TryGetProperty("device_id", out var devEl) ? (devEl.GetString() ?? string.Empty) : string.Empty;
        if (string.IsNullOrWhiteSpace(token))
            throw new InvalidOperationException("云端未返回访问令牌。");

        _accessToken = token;
        _cloudDeviceId = deviceId;
        User = new CloudUserProfile(Id: accountId, DisplayName: cleanUser, Identifier: cleanUser);
        _secrets.SetSecret(AccessTokenKey, _accessToken);
        _secrets.SetSecret(CloudDeviceIdKey, _cloudDeviceId);
        _secrets.SetSecret(UserProfileKey, JsonSerializer.Serialize(User));
        CloudAuthContextUpdated?.Invoke(Config.NormalizedCloudUrl, _accessToken);
        StateChanged?.Invoke();

        await SyncAccountStateSilentlyAsync();
    }

    // --- Pro Redeem Code (`POST /v1/products/tally/redemptions`) ---

    public async Task<RedeemCodeResponse> RedeemCodeAsync(string rawCode, CancellationToken ct = default)
    {
        EnsureConfigured();
        var normalized = (rawCode ?? string.Empty).Trim().Replace(" ", "").ToUpperInvariant();
        if (normalized.Length < 10) throw new InvalidOperationException("请输入完整的兑换卡密（TALLY-PRO-...）。");

        var raw = await SendRawAsync(
            "POST",
            "/v1/products/tally/redemptions",
            new { code = normalized },
            authenticated: true,
            extraHeaders: new Dictionary<string, string> { ["Idempotency-Key"] = Guid.NewGuid().ToString() },
            ct);

        ApplyLiveEntitlementJson(raw);
        var label = string.IsNullOrWhiteSpace(PlanExpiresAtText)
            ? "Pro 会员已生效"
            : $"Pro 会员已生效（有效期至 {PlanExpiresAtText}）";
        RedeemHistory.Insert(0, new CloudRedeemRecord(
            Code: normalized,
            RewardKind: "pro_duration",
            RewardLabel: label,
            RedeemedAtMs: DateTimeOffset.UtcNow.ToUnixTimeMilliseconds()));
        await RefreshRelayLeaseSilentlyAsync();
        StateChanged?.Invoke();
        return new RedeemCodeResponse(
            Ok: true,
            Code: normalized,
            RewardKind: "pro_duration",
            RewardLabel: label,
            RelayToken: RelayToken);
    }

    public async Task<string?> CreateHostBindingCodeAsync(CancellationToken ct = default)
    {
        if (!IsFeatureEnabled || !IsAuthenticated) return null;
        var reg = DeviceRegistrationProvider?.Invoke();
        if (reg is null || string.IsNullOrWhiteSpace(reg.EndpointId) || reg.EndpointId.Length != 64)
            return null;

        try
        {
            var directAddrs = string.IsNullOrWhiteSpace(reg.LanHint) ? Array.Empty<string>() : new[] { reg.LanHint };
            var tsIp = string.IsNullOrWhiteSpace(reg.TailscaleIp) ? null : reg.TailscaleIp;
            var devCode = string.IsNullOrWhiteSpace(reg.DeviceCode) ? null : reg.DeviceCode;
            var raw = await SendRawAsync("POST", "/v1/products/tally/hosts/binding-codes", new
            {
                network_mode = "tally",
                endpoint_id = reg.EndpointId,
                host_auth_version = 1,
                connection_hints = new { direct_addrs = directAddrs, tailscale_ip = tsIp, device_code = devCode }
            }, authenticated: true, extraHeaders: null, ct);

            using var doc = JsonDocument.Parse(raw);
            if (doc.RootElement.TryGetProperty("binding_code", out var bcEl))
            {
                var bc = bcEl.GetString() ?? string.Empty;
                if (!string.IsNullOrWhiteSpace(bc))
                {
                    LatestBindingCode = bc;
                    StateChanged?.Invoke();
                    return bc;
                }
            }
        }
        catch { }
        return null;
    }

    public async Task SyncAccountStateSilentlyAsync()
    {
        if (!IsFeatureEnabled || !IsAuthenticated) return;
        try
        {
            var meRaw = await SendRawAsync("GET", "/v1/me", body: null, authenticated: true, extraHeaders: null, CancellationToken.None);
            using var doc = JsonDocument.Parse(meRaw);
            var root = doc.RootElement;
            var accountId = root.TryGetProperty("account_id", out var a) ? (a.GetString() ?? User?.Id ?? "") : (User?.Id ?? "");
            var masked = root.TryGetProperty("masked_email", out var m) ? (m.GetString() ?? User?.Identifier ?? "") : (User?.Identifier ?? "");
            if (root.TryGetProperty("current_device_id", out var d) && !string.IsNullOrWhiteSpace(d.GetString()))
            {
                _cloudDeviceId = d.GetString()!;
                _secrets.SetSecret(CloudDeviceIdKey, _cloudDeviceId);
            }
            User = new CloudUserProfile(Id: accountId, DisplayName: masked, Identifier: masked);
            _secrets.SetSecret(UserProfileKey, JsonSerializer.Serialize(User));
        }
        catch { }

        try
        {
            var entRaw = await SendRawAsync("GET", "/v1/products/tally/entitlements", body: null, authenticated: true, extraHeaders: null, CancellationToken.None);
            ApplyLiveEntitlementJson(entRaw);
        }
        catch { }

        CloudAuthContextUpdated?.Invoke(Config.NormalizedCloudUrl, _accessToken);
        if (_enableHostSync)
        {
            await EnsureHostSelfRegisteredAsync();
            await RefreshDevicesAndHostsSilentlyAsync();
            await SendBoundHostHeartbeatIfBoundAsync();
            await RefreshRelayLeaseSilentlyAsync();
        }
        StateChanged?.Invoke();
    }

    public async Task EnsureHostSelfRegisteredAsync(string? replaceHostId = null)
    {
        if (!_enableHostSync || !IsFeatureEnabled || !IsAuthenticated) return;
        var reg = DeviceRegistrationProvider?.Invoke();
        if (reg is null || string.IsNullOrWhiteSpace(reg.EndpointId) || reg.EndpointId.Length != 64) return;
        try
        {
            var directAddrs = string.IsNullOrWhiteSpace(reg.LanHint) ? Array.Empty<string>() : new[] { reg.LanHint };
            var tsIp = string.IsNullOrWhiteSpace(reg.TailscaleIp) ? null : reg.TailscaleIp;
            var devCode = string.IsNullOrWhiteSpace(reg.DeviceCode) ? null : reg.DeviceCode;
            var payload = new Dictionary<string, object?>
            {
                ["endpoint_id"] = reg.EndpointId,
                ["display_name"] = string.IsNullOrWhiteSpace(reg.DeviceName) ? Environment.MachineName : reg.DeviceName,
                ["preferred_network"] = "tally",
                ["host_auth_version"] = 1,
                ["connection_hints"] = new { direct_addrs = directAddrs, tailscale_ip = tsIp, device_code = devCode }
            };
            if (!string.IsNullOrWhiteSpace(replaceHostId))
                payload["replace_host_id"] = replaceHostId.Trim();

            var headers = new Dictionary<string, string>
            {
                ["Content-Type"] = "application/json",
                ["Authorization"] = $"Bearer {_accessToken}"
            };
            var url = Config.NormalizedCloudUrl + "/v1/products/tally/hosts/self-register";
            var bodyJson = JsonSerializer.Serialize(payload);
            var (status, raw, _) = await _httpHandler("POST", url, headers, bodyJson, 15000, CancellationToken.None);

            if (status is >= 200 and < 300)
            {
                using var doc = JsonDocument.Parse(raw);
                var root = doc.RootElement;
                if (root.TryGetProperty("host_id", out var hEl) && !string.IsNullOrWhiteSpace(hEl.GetString()))
                    _boundHostId = hEl.GetString()!;
                if (root.TryGetProperty("quota_state", out var qEl) && !string.IsNullOrWhiteSpace(qEl.GetString()))
                    CurrentHostQuotaState = qEl.GetString()!;
                if (root.TryGetProperty("max_bound_hosts", out var mEl) && mEl.TryGetInt32(out var maxH) && maxH > 0)
                    MaxBoundHosts = maxH;
                if (root.TryGetProperty("active_count", out var aEl) && aEl.TryGetInt32(out var activeC))
                    ActiveHostCount = Math.Max(0, activeC);
                PendingHostQuotaExceeded = null;
            }
            else if (status == 409)
            {
                using var doc = JsonDocument.Parse(raw);
                var root = doc.RootElement;
                var code = root.TryGetProperty("code", out var cEl) ? (cEl.GetString() ?? "") : "";
                if (string.Equals(code, "host_quota_exceeded", StringComparison.OrdinalIgnoreCase))
                {
                    var maxH = root.TryGetProperty("max_bound_hosts", out var mhEl) && mhEl.TryGetInt32(out var m1)
                        ? m1
                        : (root.TryGetProperty("limit", out var lEl) && lEl.TryGetInt32(out var m2) ? m2 : EffectiveMaxBoundHosts);
                    var activeC = root.TryGetProperty("active_count", out var acEl) && acEl.TryGetInt32(out var a1) ? a1 : maxH;
                    var planId = root.TryGetProperty("plan_id", out var pEl) ? (pEl.GetString() ?? Entitlement.Plan) : Entitlement.Plan;
                    var hosts = new List<BoundHostQuotaConflictItem>();
                    if (root.TryGetProperty("active_hosts", out var arr) && arr.ValueKind == JsonValueKind.Array)
                    {
                        foreach (var el in arr.EnumerateArray())
                        {
                            hosts.Add(new BoundHostQuotaConflictItem(
                                HostId: el.TryGetProperty("host_id", out var hid) ? (hid.GetString() ?? "") : "",
                                HostDeviceId: el.TryGetProperty("host_device_id", out var hdid) ? (hdid.GetString() ?? "") : "",
                                DisplayName: el.TryGetProperty("display_name", out var dn) ? (dn.GetString() ?? "Tally Host") : "Tally Host",
                                Platform: el.TryGetProperty("platform", out var pf) ? (pf.GetString() ?? "windows") : "windows",
                                Online: el.TryGetProperty("online", out var on) && on.ValueKind == JsonValueKind.True,
                                QuotaState: el.TryGetProperty("quota_state", out var qs) ? (qs.GetString() ?? "active") : "active"));
                        }
                    }
                    MaxBoundHosts = Math.Max(1, maxH);
                    ActiveHostCount = Math.Max(0, activeC);
                    PendingHostQuotaExceeded = new HostQuotaExceededInfo(MaxBoundHosts, ActiveHostCount, planId, hosts);
                }
            }
        }
        catch { }
    }

    public async Task<bool> ReplaceAndBindCurrentHostAsync(string replaceHostId)
    {
        if (string.IsNullOrWhiteSpace(replaceHostId)) return false;
        await EnsureHostSelfRegisteredAsync(replaceHostId);
        await RefreshDevicesAndHostsSilentlyAsync();
        await RefreshRelayLeaseSilentlyAsync();
        StateChanged?.Invoke();
        return PendingHostQuotaExceeded is null && !string.IsNullOrWhiteSpace(_boundHostId);
    }

    public void DismissHostQuotaExceededPrompt()
    {
        PendingHostQuotaExceeded = null;
        StateChanged?.Invoke();
    }

    public async Task<bool> UnbindHostAsync(string hostId)
    {
        if (!IsFeatureEnabled || !IsAuthenticated || string.IsNullOrWhiteSpace(hostId)) return false;
        try
        {
            await SendRawAsync("DELETE", $"/v1/products/tally/hosts/{Uri.EscapeDataString(hostId.Trim())}", body: null, authenticated: true, extraHeaders: null, CancellationToken.None);
            if (string.Equals(_boundHostId, hostId.Trim(), StringComparison.OrdinalIgnoreCase))
            {
                _boundHostId = string.Empty;
                CurrentHostQuotaState = "active";
            }
            await RefreshDevicesAndHostsSilentlyAsync();
            await RefreshRelayLeaseSilentlyAsync();
            StateChanged?.Invoke();
            return true;
        }
        catch { return false; }
    }

    public async Task<bool> ActivateHostAsync(string hostId)
    {
        if (!IsFeatureEnabled || !IsAuthenticated || string.IsNullOrWhiteSpace(hostId)) return false;
        try
        {
            await SendRawAsync("POST", $"/v1/products/tally/hosts/{Uri.EscapeDataString(hostId.Trim())}/activate", new { }, authenticated: true, extraHeaders: null, CancellationToken.None);
            await RefreshDevicesAndHostsSilentlyAsync();
            await RefreshRelayLeaseSilentlyAsync();
            StateChanged?.Invoke();
            return true;
        }
        catch { return false; }
    }

    private async Task RefreshDevicesAndHostsSilentlyAsync()
    {
        var items = new List<CloudDeviceItem>();
        try
        {
            var devRaw = await SendRawAsync("GET", "/v1/devices", body: null, authenticated: true, extraHeaders: null, CancellationToken.None);
            using var doc = JsonDocument.Parse(devRaw);
            if (doc.RootElement.TryGetProperty("devices", out var arr) && arr.ValueKind == JsonValueKind.Array)
            {
                foreach (var el in arr.EnumerateArray())
                {
                    var devId = el.TryGetProperty("device_id", out var idEl) ? (idEl.GetString() ?? "") : "";
                    var platform = el.TryGetProperty("platform", out var pEl) ? (pEl.GetString() ?? "") : "";
                    var name = el.TryGetProperty("device_name", out var nEl) ? (nEl.GetString() ?? "") : "";
                    var isCurrent = el.TryGetProperty("is_current", out var cEl) && cEl.ValueKind == JsonValueKind.True;
                    var isHost = platform.Equals("macos", StringComparison.OrdinalIgnoreCase) ||
                                 platform.Equals("windows", StringComparison.OrdinalIgnoreCase);
                    items.Add(new CloudDeviceItem(
                        DeviceId: devId,
                        DeviceName: name,
                        Platform: platform,
                        DeviceRole: isHost ? "host" : "mobile",
                        Online: isCurrent));
                }
            }
        }
        catch { }

        try
        {
            var hostsRaw = await SendRawAsync("GET", "/v1/products/tally/hosts", body: null, authenticated: true, extraHeaders: null, CancellationToken.None);
            using var doc = JsonDocument.Parse(hostsRaw);
            var root = doc.RootElement;
            if (root.TryGetProperty("max_bound_hosts", out var maxEl) && maxEl.TryGetInt32(out var maxVal) && maxVal > 0)
                MaxBoundHosts = maxVal;
            else if (root.TryGetProperty("seats", out var seatsEl) && seatsEl.ValueKind == JsonValueKind.Object &&
                     seatsEl.TryGetProperty("limit", out var limitEl) && limitEl.TryGetInt32(out var limVal) && limVal > 0)
                MaxBoundHosts = limVal;

            var myEndpoint = DeviceRegistrationProvider?.Invoke().EndpointId ?? string.Empty;
            _boundHostId = string.Empty;
            CurrentHostQuotaState = "active";
            var activeSeen = 0;
            if (root.TryGetProperty("hosts", out var arr) && arr.ValueKind == JsonValueKind.Array)
            {
                foreach (var h in arr.EnumerateArray())
                {
                    var hostId = h.TryGetProperty("host_id", out var hidEl) ? (hidEl.GetString() ?? "") : "";
                    var hostDevId = h.TryGetProperty("host_device_id", out var hdidEl) ? (hdidEl.GetString() ?? "") : "";
                    var ep = h.TryGetProperty("endpoint_id", out var epEl) ? (epEl.GetString() ?? "") : "";
                    var name = h.TryGetProperty("display_name", out var nEl) ? (nEl.GetString() ?? "") : "";
                    var platform = h.TryGetProperty("platform", out var pEl) ? (pEl.GetString() ?? "windows") : "windows";
                    var statusStr = h.TryGetProperty("status", out var stEl) ? (stEl.GetString() ?? "active") : "active";
                    var quotaState = h.TryGetProperty("quota_state", out var qsEl) && !string.IsNullOrWhiteSpace(qsEl.GetString())
                        ? qsEl.GetString()!
                        : (statusStr.Equals("suspended", StringComparison.OrdinalIgnoreCase) ? "frozen_over_quota" : "active");
                    if (!quotaState.Equals("frozen_over_quota", StringComparison.OrdinalIgnoreCase)) activeSeen++;
                    var online = h.TryGetProperty("online", out var onEl) && onEl.ValueKind == JsonValueKind.True;
                    if (hostDevId == _cloudDeviceId || (!string.IsNullOrEmpty(myEndpoint) && ep == myEndpoint))
                    {
                        _boundHostId = hostId;
                        CurrentHostQuotaState = quotaState;
                    }
                    var idx = items.FindIndex(x => x.DeviceId == hostDevId);
                    var updated = new CloudDeviceItem(
                        DeviceId: hostDevId,
                        HostId: hostId,
                        EndpointId: ep,
                        DeviceName: name,
                        Platform: platform,
                        DeviceRole: "host",
                        Online: online,
                        QuotaState: quotaState);
                    if (idx >= 0) items[idx] = updated;
                    else items.Add(updated);
                }
            }
            ActiveHostCount = root.TryGetProperty("active_count", out var acEl) && acEl.TryGetInt32(out var acVal)
                ? Math.Max(0, acVal)
                : activeSeen;
        }
        catch { }

        SyncedDevices = items;
    }

    private async Task SendBoundHostHeartbeatIfBoundAsync()
    {
        if (string.IsNullOrWhiteSpace(_boundHostId)) return;
        if (IsHostRunningProvider is not null && !IsHostRunningProvider()) return;
        var reg = DeviceRegistrationProvider?.Invoke();
        if (reg is null || reg.EndpointId.Length != 64) return;
        try
        {
            var directAddrs = string.IsNullOrWhiteSpace(reg.LanHint) ? Array.Empty<string>() : new[] { reg.LanHint };
            var tsIp = string.IsNullOrWhiteSpace(reg.TailscaleIp) ? null : reg.TailscaleIp;
            var devCode = string.IsNullOrWhiteSpace(reg.DeviceCode) ? null : reg.DeviceCode;
            await SendRawAsync("POST", $"/v1/products/tally/hosts/{_boundHostId}/heartbeat", new
            {
                endpoint_id = reg.EndpointId,
                preferred_network = "tally",
                host_auth_version = 1,
                connection_hints = new { direct_addrs = directAddrs, tailscale_ip = tsIp, device_code = devCode }
            }, authenticated: true, extraHeaders: null, CancellationToken.None);
        }
        catch { }
    }

    public void NotifyHostRunningStateChanged()
    {
        if (!IsFeatureEnabled) return;
        var hostRunning = IsHostRunningProvider?.Invoke() ?? true;
        if (!hostRunning)
        {
            if (RelayToken is not null || !string.IsNullOrEmpty(_activeRelayTicket))
            {
                _activeRelayTicket = string.Empty;
                RelayToken = null;
                RelayTokenUpdated?.Invoke(null);
            }
            if (IsAuthenticated && !string.IsNullOrWhiteSpace(_boundHostId))
            {
                _ = NotifyHostOfflineAsync();
            }
            return;
        }
        if (IsAuthenticated && !string.IsNullOrWhiteSpace(_boundHostId))
        {
            _ = RefreshRelayLeaseSilentlyAsync();
            _ = SendBoundHostHeartbeatIfBoundAsync();
        }
    }

    public async Task NotifyHostOfflineAsync()
    {
        if (!IsFeatureEnabled || !IsAuthenticated || string.IsNullOrWhiteSpace(_boundHostId)) return;
        try
        {
            await SendRawAsync("POST", $"/v1/products/tally/hosts/{_boundHostId}/offline", new { }, authenticated: true, extraHeaders: null, CancellationToken.None);
        }
        catch { }
    }

    public async Task RefreshRelayLeaseSilentlyAsync()
    {
        if (!IsFeatureEnabled || !IsAuthenticated) return;
        var hostRunning = IsHostRunningProvider?.Invoke() ?? true;
        if (!hostRunning || !(Entitlement.Features?.ProRelay ?? false) || string.IsNullOrWhiteSpace(_boundHostId))
        {
            if (RelayToken is not null)
            {
                _activeRelayTicket = string.Empty;
                RelayToken = null;
                RelayTokenUpdated?.Invoke(null);
            }
            return;
        }
        var reg = DeviceRegistrationProvider?.Invoke();
        if (reg is null || reg.EndpointId.Length != 64) return;

        try
        {
            var payload = new Dictionary<string, object?>
            {
                ["endpoint"] = reg.EndpointId,
                ["host"] = reg.EndpointId,
                ["host_id"] = _boundHostId
            };
            if (!string.IsNullOrWhiteSpace(_activeRelayTicket))
                payload["ticket"] = _activeRelayTicket;

            var raw = await SendRawAsync("POST", "/v1/products/tally/relay/lease", payload, authenticated: true, extraHeaders: null, CancellationToken.None);
            using var doc = JsonDocument.Parse(raw);
            var root = doc.RootElement;
            var ticket = root.TryGetProperty("ticket", out var tEl) ? (tEl.GetString() ?? "") : "";
            var relayUrl = root.TryGetProperty("relay_url", out var rEl) ? (rEl.GetString() ?? string.Empty).Trim() : string.Empty;
            var ttl = root.TryGetProperty("ttl_seconds", out var ttlEl) && ttlEl.TryGetInt32(out var s) ? s : 55;
            var udpEnabled = !root.TryGetProperty("udp_relay_enabled", out var udpEl)
                || (udpEl.ValueKind is JsonValueKind.True or JsonValueKind.False ? udpEl.GetBoolean() : true);
            var rawUdpPort = root.TryGetProperty("udp_relay_port", out var portEl) && portEl.TryGetInt32(out var p) ? p : 7842;
            var udpPort = udpEnabled ? Math.Clamp(rawUdpPort, 0, 65535) : 0;
            var relayPool = new List<string>();
            if (!string.IsNullOrWhiteSpace(relayUrl)) relayPool.Add(relayUrl);
            if (root.TryGetProperty("relay_urls", out var rArr) && rArr.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in rArr.EnumerateArray())
                {
                    var u = (item.GetString() ?? string.Empty).Trim();
                    if (!string.IsNullOrWhiteSpace(u) && !relayPool.Contains(u, StringComparer.OrdinalIgnoreCase))
                        relayPool.Add(u);
                }
            }
            if (!string.IsNullOrWhiteSpace(ticket) && !string.IsNullOrWhiteSpace(relayUrl))
            {
                _activeRelayTicket = ticket;
                var token = new RelayTokenResponse(
                    CoordUrl: string.Empty,
                    RelayUrl: relayUrl,
                    RelayUrls: relayPool,
                    RelayAuthToken: ticket,
                    RelayProfile: "pro",
                    ExpiresAtMs: DateTimeOffset.UtcNow.AddSeconds(ttl).ToUnixTimeMilliseconds(),
                    UdpRelayEnabled: udpEnabled,
                    UdpRelayPort: udpPort);
                RelayToken = token;
                RelayTokenUpdated?.Invoke(token);
            }
        }
        catch { }
    }

    public async Task SubmitOfflineInboxAlertAsync(
        string eventRef,
        string sessionId,
        string hostName,
        string agentName,
        string projectName,
        string phase,
        string title,
        string body,
        long occurredAtMs)
    {
        if (!IsFeatureEnabled || !IsAuthenticated || !_enableHostSync) return;
        try
        {
            var cleanPhase = phase is "needs_attention" or "failed" or "completed" ? phase : "completed";
            var payload = new
            {
                event_ref = eventRef.Length > 96 ? eventRef[..96] : eventRef,
                session_id = sessionId.Length > 128 ? sessionId[..128] : sessionId,
                host_name = hostName.Length > 96 ? hostName[..96] : hostName,
                agent_name = agentName.Length > 64 ? agentName[..64] : agentName,
                project_name = projectName.Length > 96 ? projectName[..96] : projectName,
                phase = cleanPhase,
                title = title.Length > 160 ? title[..160] : title,
                body = body.Length > 400 ? body[..400] : body,
                occurred_at_ms = occurredAtMs
            };
            await SendRawAsync("POST", "/v1/tally/inbox-alerts", payload, authenticated: true, extraHeaders: null, CancellationToken.None);
        }
        catch { }
    }

    public async Task<bool> ClaimFreeTrialAsync()
    {
        if (!IsFeatureEnabled || !IsAuthenticated) return false;
        try
        {
            await SendRawAsync("POST", "/v1/products/tally/trials", new { offer_id = "trial" }, authenticated: true, extraHeaders: null, CancellationToken.None);
            await SyncAccountStateSilentlyAsync();
            return IsPro;
        }
        catch
        {
            return false;
        }
    }

    public async Task LogoutAsync()
    {
        if (IsFeatureEnabled && !string.IsNullOrEmpty(_accessToken))
        {
            try
            {
                await SendRawAsync("POST", "/v1/auth/logout", new { }, authenticated: true, extraHeaders: null, CancellationToken.None);
            }
            catch { }
        }
        ClearLocalSession();
    }

    private void ClearLocalSession()
    {
        _accessToken = string.Empty;
        _cloudDeviceId = string.Empty;
        _boundHostId = string.Empty;
        _activeRelayTicket = string.Empty;
        LatestBindingCode = string.Empty;
        PlanExpiresAtText = string.Empty;
        User = null;
        Entitlement = EntitlementPayload.FreeFallback();
        IsOfflineGrace = false;
        RelayToken = null;
        LatestNetworkConfig = null;
        SyncedDevices.Clear();
        MaxBoundHosts = 1;
        ActiveHostCount = 0;
        CurrentHostQuotaState = "active";
        PendingHostQuotaExceeded = null;
        RedeemHistory.Clear();
        _secrets.SetSecret(AccessTokenKey, string.Empty);
        _secrets.SetSecret(CloudDeviceIdKey, string.Empty);
        _secrets.SetSecret(UserProfileKey, string.Empty);
        _secrets.SetSecret(CachedEntitlementKey, string.Empty);
        CloudAuthContextUpdated?.Invoke(string.Empty, string.Empty);
        CloudSessionCleared?.Invoke();
        RelayTokenUpdated?.Invoke(null);
        StateChanged?.Invoke();
    }

    private void ApplyLiveEntitlementJson(string raw)
    {
        using var doc = JsonDocument.Parse(raw);
        var root = doc.RootElement;
        var planId = root.TryGetProperty("plan_id", out var pEl) ? (pEl.GetString() ?? "free").ToLowerInvariant() : "free";
        var status = root.TryGetProperty("status", out var sEl) ? (sEl.GetString() ?? "active").ToLowerInvariant() : "active";
        var expiresIso = root.TryGetProperty("expires_at", out var eEl) && eEl.ValueKind == JsonValueKind.String
            ? (eEl.GetString() ?? string.Empty)
            : string.Empty;

        var hostedRelay = planId == "pro";
        var hostedAlerts = true;
        var highFps = true;
        var highFpsLimitedFree = false;
        if (root.TryGetProperty("capabilities", out var caps) && caps.ValueKind == JsonValueKind.Object)
        {
            if (caps.TryGetProperty("hosted_relay", out var hr) && (hr.ValueKind == JsonValueKind.True || hr.ValueKind == JsonValueKind.False))
                hostedRelay = hr.GetBoolean();
            if (caps.TryGetProperty("hosted_alerts", out var ha) && (ha.ValueKind == JsonValueKind.True || ha.ValueKind == JsonValueKind.False))
                hostedAlerts = ha.GetBoolean();
            if (caps.TryGetProperty("high_fps", out var hf) && (hf.ValueKind == JsonValueKind.True || hf.ValueKind == JsonValueKind.False))
                highFps = hf.GetBoolean();
            if (caps.TryGetProperty("high_fps_limited_free", out var hflf) && (hflf.ValueKind == JsonValueKind.True || hflf.ValueKind == JsonValueKind.False))
                highFpsLimitedFree = hflf.GetBoolean();
        }
        var maxHosts = planId == "pro" ? 4 : 1;
        if (root.TryGetProperty("quotas", out var quotas) && quotas.ValueKind == JsonValueKind.Object)
        {
            if (quotas.TryGetProperty("max_bound_hosts", out var mh) && mh.TryGetInt32(out var mhVal))
                maxHosts = mhVal;
        }
        MaxBoundHosts = Math.Max(1, maxHosts);

        var isPro = planId == "pro" && (status == "active" || status == "trialing");
        var now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        Entitlement = new EntitlementPayload(
            SchemaVersion: 2,
            UserId: User?.Id ?? string.Empty,
            Plan: isPro ? "pro" : "free",
            PlanStatus: status,
            IssuedAtMs: now,
            ExpiresAtMs: now + 86_400_000,
            GraceUntilMs: now + 3L * 86_400_000,
            Features: new EntitlementFeatures(
                ManagedAi: true,
                ManagedStt: true,
                ProRelay: hostedRelay,
                AccountDeviceSync: true,
                CloudBlindPush: hostedAlerts,
                MobileTeleprompter: true,
                HighFps: highFps,
                HighFpsLimitedFree: highFpsLimitedFree),
            Limits: new EntitlementLimits(
                MaxSyncedHosts: maxHosts,
                MaxSyncedMobiles: isPro ? 5 : 1,
                RelayProfile: hostedRelay ? "pro" : "economy",
                RelayMaxBitrateBps: hostedRelay ? 8_000_000 : 1_500_000,
                RelayMaxFps: hostedRelay ? 60 : 20,
                RelayMaxLongEdge: hostedRelay ? 2560 : 1600,
                DailyRemoteCommands: isPro ? 9999 : 20,
                DailyPushLimit: isPro ? 9999 : 30,
                TeleprompterFreeMinutes: isPro ? 9999 : 5),
            Usage: new EntitlementUsage(
                AiCreditsUsed: 0,
                AiCreditsTotal: isPro ? 1000 : 30,
                SttMinutesUsed: 0,
                SttMinutesTotal: isPro ? 600 : 30,
                SyncedDevicesCount: SyncedDevices.Count));

        PlanExpiresAtText = expiresIso.Length >= 10 ? expiresIso[..10] : string.Empty;
        IsOfflineGrace = false;
        if (root.TryGetProperty("network", out var netEl) && netEl.ValueKind == JsonValueKind.Object)
        {
            var coordUrl = netEl.TryGetProperty("coord_url", out var cu) ? (cu.GetString() ?? string.Empty).Trim().TrimEnd('/') : string.Empty;
            var directDomains = new List<string>();
            if (netEl.TryGetProperty("direct_domains", out var dd) && dd.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in dd.EnumerateArray())
                {
                    var d = (item.GetString() ?? string.Empty).Trim();
                    if (!string.IsNullOrEmpty(d)) directDomains.Add(d);
                }
            }
            var netCfg = new CloudNetworkConfig(coordUrl, directDomains);
            LatestNetworkConfig = netCfg;
            CloudNetworkConfigUpdated?.Invoke(netCfg);
        }
        _secrets.SetSecret(CachedEntitlementKey, raw);
    }

    private void RestorePersistedSession()
    {
        if (!IsFeatureEnabled) return;
        _accessToken = _secrets.GetSecret(AccessTokenKey);
        _cloudDeviceId = _secrets.GetSecret(CloudDeviceIdKey);
        var userRaw = _secrets.GetSecret(UserProfileKey);
        if (!string.IsNullOrEmpty(userRaw))
        {
            try { User = JsonSerializer.Deserialize<CloudUserProfile>(userRaw); } catch { }
        }
        var entRaw = _secrets.GetSecret(CachedEntitlementKey);
        if (!string.IsNullOrEmpty(entRaw))
        {
            try { ApplyLiveEntitlementJson(entRaw); } catch { }
        }
    }

    private void EnsureConfigured()
    {
        if (!IsFeatureEnabled) throw new InvalidOperationException("未配置 Tally Cloud 服务地址。");
    }

    private async Task<string> SendRawAsync(
        string method,
        string path,
        object? body,
        bool authenticated,
        Dictionary<string, string>? extraHeaders,
        CancellationToken ct)
    {
        var headers = new Dictionary<string, string>();
        string? bodyJson = null;
        if (body is not null)
        {
            bodyJson = JsonSerializer.Serialize(body);
            headers["Content-Type"] = "application/json";
        }
        if (authenticated && !string.IsNullOrEmpty(_accessToken))
        {
            headers["Authorization"] = $"Bearer {_accessToken}";
        }
        if (extraHeaders is not null)
        {
            foreach (var kv in extraHeaders) headers[kv.Key] = kv.Value;
        }

        var url = Config.NormalizedCloudUrl + path;
        var (status, raw, netErr) = await _httpHandler(method, url, headers, bodyJson, 15000, ct);

        if (status == 401 && authenticated)
        {
            ClearLocalSession();
            throw new InvalidOperationException("登录状态已过期，请重新登录。");
        }
        if (status is < 200 or >= 300)
        {
            throw new InvalidOperationException(ExtractError(status, raw, netErr));
        }
        return raw;
    }

    private static string ExtractError(int status, string raw, string netErr)
    {
        if (status == 0 && !string.IsNullOrWhiteSpace(netErr))
            return $"无法连接 Tally Cloud：{netErr}";
        var code = string.Empty;
        try
        {
            using var doc = JsonDocument.Parse(raw);
            var root = doc.RootElement;
            if (root.TryGetProperty("message", out var m) && !string.IsNullOrWhiteSpace(m.GetString()))
                code = m.GetString()!;
            else if (root.TryGetProperty("detail", out var d) && d.ValueKind == JsonValueKind.String && !string.IsNullOrWhiteSpace(d.GetString()))
                code = d.GetString()!;
            else if (root.TryGetProperty("error", out var e) && !string.IsNullOrWhiteSpace(e.GetString()))
                code = e.GetString()!;
            else if (root.TryGetProperty("code", out var c) && !string.IsNullOrWhiteSpace(c.GetString()))
                code = c.GetString()!;
        }
        catch { }

        return code switch
        {
            "invalid_credentials" => "用户名或密码错误。",
            "username_taken" => "该用户名已被注册。",
            "code_already_redeemed" => "该卡密已被兑换。",
            "code_invalid" or "code_not_found" => "卡密无效或不存在。",
            "code_expired" => "该卡密已过期。",
            "rate_limited" => "请求过于频繁，请稍后再试。",
            "" => $"云端请求失败 (HTTP {status})",
            _ => code
        };
    }

    public void Dispose()
    {
        StopBackgroundLifecycle();
    }
}
