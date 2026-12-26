using System;
using System.Collections.Generic;
using System.Text.Json.Serialization;

namespace DingPin.Windows.Models;

public sealed record CloudNetworkConfig(
    [property: JsonPropertyName("coord_url")] string CoordUrl = "",
    [property: JsonPropertyName("direct_domains")] List<string>? DirectDomains = null);

public sealed record CloudConfig(
    [property: JsonPropertyName("cloud_url")] string CloudUrl = "",
    [property: JsonPropertyName("cloud_entitlement_pubkey")] string EntitlementPubkeyB64 = "")
{
    [JsonIgnore]
    public string NormalizedCloudUrl => (CloudUrl ?? string.Empty).Trim().TrimEnd('/');

    [JsonIgnore]
    public bool IsEnabled => !string.IsNullOrWhiteSpace(NormalizedCloudUrl);
}

public sealed record CloudUserProfile(
    [property: JsonPropertyName("id")] string Id = "",
    [property: JsonPropertyName("display_name")] string DisplayName = "",
    [property: JsonPropertyName("identifier")] string Identifier = "",
    [property: JsonPropertyName("email")] string Email = "",
    [property: JsonPropertyName("phone")] string Phone = "",
    [property: JsonPropertyName("avatar_url")] string AvatarUrl = "");

public sealed record SignedEntitlementEnvelope(
    [property: JsonPropertyName("payload_b64")] string PayloadB64 = "",
    [property: JsonPropertyName("signature_b64")] string SignatureB64 = "",
    [property: JsonPropertyName("key_id")] string KeyId = "k1");

public sealed record EntitlementFeatures(
    [property: JsonPropertyName("managed_ai")] bool ManagedAi = true,
    [property: JsonPropertyName("managed_stt")] bool ManagedStt = true,
    [property: JsonPropertyName("pro_relay")] bool ProRelay = false,
    [property: JsonPropertyName("account_device_sync")] bool AccountDeviceSync = true,
    [property: JsonPropertyName("cloud_blind_push")] bool CloudBlindPush = true,
    [property: JsonPropertyName("mobile_teleprompter")] bool MobileTeleprompter = true,
    [property: JsonPropertyName("high_fps")] bool HighFps = true,
    [property: JsonPropertyName("high_fps_limited_free")] bool HighFpsLimitedFree = false);

public sealed record EntitlementLimits(
    [property: JsonPropertyName("max_synced_hosts")] int MaxSyncedHosts = 1,
    [property: JsonPropertyName("max_synced_mobiles")] int MaxSyncedMobiles = 1,
    [property: JsonPropertyName("relay_profile")] string RelayProfile = "economy",
    [property: JsonPropertyName("relay_max_bitrate_bps")] int RelayMaxBitrateBps = 1_500_000,
    [property: JsonPropertyName("relay_max_fps")] int RelayMaxFps = 20,
    [property: JsonPropertyName("relay_max_long_edge")] int RelayMaxLongEdge = 1600,
    [property: JsonPropertyName("daily_remote_commands")] int DailyRemoteCommands = 20,
    [property: JsonPropertyName("daily_push_limit")] int DailyPushLimit = 30,
    [property: JsonPropertyName("teleprompter_free_minutes")] int TeleprompterFreeMinutes = 5);

public sealed record EntitlementUsage(
    [property: JsonPropertyName("ai_credits_used")] int AiCreditsUsed = 0,
    [property: JsonPropertyName("ai_credits_total")] int AiCreditsTotal = 30,
    [property: JsonPropertyName("stt_minutes_used")] int SttMinutesUsed = 0,
    [property: JsonPropertyName("stt_minutes_total")] int SttMinutesTotal = 30,
    [property: JsonPropertyName("remote_commands_today")] int RemoteCommandsToday = 0,
    [property: JsonPropertyName("synced_devices_count")] int SyncedDevicesCount = 1);

public sealed record EntitlementPayload(
    [property: JsonPropertyName("schema_version")] int SchemaVersion = 1,
    [property: JsonPropertyName("user_id")] string UserId = "",
    [property: JsonPropertyName("plan")] string Plan = "free",
    [property: JsonPropertyName("plan_status")] string PlanStatus = "active",
    [property: JsonPropertyName("period_end_ms")] long PeriodEndMs = 0,
    [property: JsonPropertyName("issued_at_ms")] long IssuedAtMs = 0,
    [property: JsonPropertyName("expires_at_ms")] long ExpiresAtMs = 0,
    [property: JsonPropertyName("grace_until_ms")] long GraceUntilMs = 0,
    [property: JsonPropertyName("features")] EntitlementFeatures? Features = null,
    [property: JsonPropertyName("limits")] EntitlementLimits? Limits = null,
    [property: JsonPropertyName("usage")] EntitlementUsage? Usage = null)
{
    public static EntitlementPayload FreeFallback(string userId = "")
    {
        var now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        return new EntitlementPayload(
            SchemaVersion: 1,
            UserId: userId,
            Plan: "free",
            PlanStatus: "active",
            PeriodEndMs: 0,
            IssuedAtMs: now,
            ExpiresAtMs: now + 86_400_000,
            GraceUntilMs: now + 3L * 86_400_000,
            Features: new EntitlementFeatures(),
            Limits: new EntitlementLimits(),
            Usage: new EntitlementUsage());
    }
}

public sealed record RelayTokenResponse(
    [property: JsonPropertyName("coord_url")] string CoordUrl = "",
    [property: JsonPropertyName("relay_url")] string RelayUrl = "",
    [property: JsonPropertyName("relay_urls")] List<string>? RelayUrls = null,
    [property: JsonPropertyName("relay_auth_token")] string RelayAuthToken = "",
    [property: JsonPropertyName("relay_profile")] string RelayProfile = "economy",
    [property: JsonPropertyName("push_quota_token")] string PushQuotaToken = "",
    [property: JsonPropertyName("expires_at_ms")] long ExpiresAtMs = 0,
    [property: JsonPropertyName("udp_relay_enabled")] bool UdpRelayEnabled = true,
    [property: JsonPropertyName("udp_relay_port")] int UdpRelayPort = 7842);

public sealed record CloudDeviceRegistration(
    [property: JsonPropertyName("device_id")] string DeviceId,
    [property: JsonPropertyName("endpoint_id")] string EndpointId,
    [property: JsonPropertyName("device_code")] string DeviceCode,
    [property: JsonPropertyName("device_name")] string DeviceName,
    [property: JsonPropertyName("platform")] string Platform = "windows",
    [property: JsonPropertyName("device_role")] string DeviceRole = "host",
    [property: JsonPropertyName("app_version")] string AppVersion = "1.0.2",
    [property: JsonPropertyName("lan_hint")] string LanHint = "",
    [property: JsonPropertyName("tailscale_ip")] string TailscaleIp = "");

public sealed record CloudDeviceItem(
    [property: JsonPropertyName("device_id")] string DeviceId = "",
    [property: JsonPropertyName("host_id")] string HostId = "",
    [property: JsonPropertyName("endpoint_id")] string EndpointId = "",
    [property: JsonPropertyName("device_code")] string DeviceCode = "",
    [property: JsonPropertyName("device_name")] string DeviceName = "",
    [property: JsonPropertyName("platform")] string Platform = "",
    [property: JsonPropertyName("device_role")] string DeviceRole = "",
    [property: JsonPropertyName("lan_hint")] string LanHint = "",
    [property: JsonPropertyName("tailscale_ip")] string TailscaleIp = "",
    [property: JsonPropertyName("online")] bool Online = false,
    [property: JsonPropertyName("quota_state")] string QuotaState = "active",
    [property: JsonPropertyName("last_seen_ms")] long LastSeenMs = 0)
{
    [JsonIgnore]
    public bool IsFrozenOverQuota => string.Equals(QuotaState, "frozen_over_quota", StringComparison.OrdinalIgnoreCase);
}

public sealed record BoundHostQuotaConflictItem(
    [property: JsonPropertyName("host_id")] string HostId = "",
    [property: JsonPropertyName("host_device_id")] string HostDeviceId = "",
    [property: JsonPropertyName("display_name")] string DisplayName = "",
    [property: JsonPropertyName("platform")] string Platform = "",
    [property: JsonPropertyName("online")] bool Online = false,
    [property: JsonPropertyName("quota_state")] string QuotaState = "active");

public sealed record HostQuotaExceededInfo(
    int MaxBoundHosts,
    int ActiveCount,
    string PlanId,
    List<BoundHostQuotaConflictItem> ActiveHosts);

public sealed record CloudAuthSessionResponse(
    [property: JsonPropertyName("access_token")] string AccessToken = "",
    [property: JsonPropertyName("expires_in")] int ExpiresIn = 900,
    [property: JsonPropertyName("refresh_token")] string RefreshToken = "",
    [property: JsonPropertyName("user")] CloudUserProfile? User = null,
    [property: JsonPropertyName("entitlement")] SignedEntitlementEnvelope? Entitlement = null,
    [property: JsonPropertyName("relay_token")] RelayTokenResponse? RelayToken = null);

public sealed record CloudRedeemRecord(
    [property: JsonPropertyName("code")] string Code = "",
    [property: JsonPropertyName("reward_kind")] string RewardKind = "pro_duration",
    [property: JsonPropertyName("reward_label")] string RewardLabel = "",
    [property: JsonPropertyName("added_days")] int AddedDays = 0,
    [property: JsonPropertyName("added_ai_credits")] int AddedAiCredits = 0,
    [property: JsonPropertyName("added_stt_minutes")] int AddedSttMinutes = 0,
    [property: JsonPropertyName("redeemed_at_ms")] long RedeemedAtMs = 0);

public sealed record RedeemCodeResponse(
    [property: JsonPropertyName("ok")] bool Ok = false,
    [property: JsonPropertyName("code")] string Code = "",
    [property: JsonPropertyName("reward_kind")] string RewardKind = "pro_duration",
    [property: JsonPropertyName("reward_label")] string RewardLabel = "",
    [property: JsonPropertyName("added_days")] int AddedDays = 0,
    [property: JsonPropertyName("added_ai_credits")] int AddedAiCredits = 0,
    [property: JsonPropertyName("added_stt_minutes")] int AddedSttMinutes = 0,
    [property: JsonPropertyName("entitlement")] SignedEntitlementEnvelope? Entitlement = null,
    [property: JsonPropertyName("relay_token")] RelayTokenResponse? RelayToken = null);

public sealed record AgentVoiceReplyPayload(
    [property: JsonPropertyName("session_id")] string SessionId = "",
    [property: JsonPropertyName("agent")] string Agent = "",
    [property: JsonPropertyName("text")] string Text = "",
    [property: JsonPropertyName("submit")] bool Submit = true,
    [property: JsonPropertyName("source")] string Source = "voice_draft");

public sealed record LiveQATeleprompterEvent(
    [property: JsonPropertyName("mode")] string Mode = "live_qa",
    [property: JsonPropertyName("active")] bool Active = false,
    [property: JsonPropertyName("question")] string Question = "",
    [property: JsonPropertyName("answer_markdown")] string AnswerMarkdown = "",
    [property: JsonPropertyName("is_streaming")] bool IsStreaming = false,
    [property: JsonPropertyName("cited_sources")] List<string>? CitedSources = null,
    [property: JsonPropertyName("elapsed_seconds")] int ElapsedSeconds = 0,
    [property: JsonPropertyName("updated_at_ms")] long UpdatedAtMs = 0);
