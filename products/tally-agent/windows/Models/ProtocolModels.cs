using System.Collections.Generic;
using System.Text.Json.Serialization;

namespace DingPin.Windows.Models;

public sealed class TransportIdentitySnapshot
{
    [JsonPropertyName("device_id")] public string DeviceId { get; set; } = string.Empty;
    [JsonPropertyName("device_name")] public string DeviceName { get; set; } = string.Empty;
    [JsonPropertyName("device_code")] public string DeviceCode { get; set; } = string.Empty;
    [JsonPropertyName("formatted_code")] public string FormattedCode { get; set; } = string.Empty;
    [JsonPropertyName("endpoint_id")] public string EndpointId { get; set; } = string.Empty;
    [JsonPropertyName("cert_fingerprint")] public string CertFingerprint { get; set; } = string.Empty;
    [JsonPropertyName("host_ticket")] public string HostTicket { get; set; } = string.Empty;
    [JsonPropertyName("coord_status")] public string CoordStatus { get; set; } = string.Empty;
}

public sealed class ManagedNetworkEndpoints
{
    [JsonPropertyName("cloud_url")] public string CloudUrl { get; set; } = string.Empty;
    [JsonPropertyName("cloud_entitlement_pubkey")] public string CloudEntitlementPubkey { get; set; } = string.Empty;
    [JsonPropertyName("coord_url")] public string CoordUrl { get; set; } = string.Empty;
    [JsonPropertyName("relay_url")] public string RelayUrl { get; set; } = string.Empty;
    [JsonPropertyName("relay_configured")] public bool RelayConfigured { get; set; }
    [JsonPropertyName("direct_domains")] public List<string> DirectDomains { get; set; } = new();
    [JsonPropertyName("stun_hosts")] public List<string> StunHosts { get; set; } = new();
    [JsonPropertyName("releases_page_url")] public string ReleasesPageUrl { get; set; } = "https://github.com/daQzi/tally/releases/";
    [JsonPropertyName("sparkle_feed_url")] public string SparkleFeedUrl { get; set; } = string.Empty;
    [JsonPropertyName("is_cloud_managed")] public bool IsCloudManaged { get; set; }
}

public sealed class SelfHostedBootstrapResult
{
    [JsonPropertyName("ok")] public bool Ok { get; set; }
    [JsonPropertyName("coord_url")] public string CoordUrl { get; set; } = string.Empty;
    [JsonPropertyName("relay_urls")] public List<string> RelayUrls { get; set; } = new();
    [JsonPropertyName("direct_domains")] public List<string> DirectDomains { get; set; } = new();
    [JsonPropertyName("error")] public string Error { get; set; } = string.Empty;
}

internal sealed record NetworkOperationsSettings(
    [property: JsonPropertyName("coord_url")] string CoordUrl,
    [property: JsonPropertyName("relay_url")] string RelayUrl,
    [property: JsonPropertyName("relay_auth_token")] string RelayToken = "");

public sealed class ControlEventEnvelope
{
    [JsonPropertyName("type")] public string Type { get; set; } = string.Empty;
    [JsonPropertyName("window_id")] public uint? WindowId { get; set; }
    [JsonPropertyName("bundle_id")] public string? BundleId { get; set; }
    [JsonPropertyName("normalized")] public bool? Normalized { get; set; }
    [JsonPropertyName("x")] public float? X { get; set; }
    [JsonPropertyName("y")] public float? Y { get; set; }
    [JsonPropertyName("width")] public float? Width { get; set; }
    [JsonPropertyName("height")] public float? Height { get; set; }
    [JsonPropertyName("event_type")] public int? EventType { get; set; }
    [JsonPropertyName("button")] public uint? Button { get; set; }
    [JsonPropertyName("click_count")] public uint? ClickCount { get; set; }
    [JsonPropertyName("modifiers")] public uint? Modifiers { get; set; }
    [JsonPropertyName("delta_x")] public float? DeltaX { get; set; }
    [JsonPropertyName("delta_y")] public float? DeltaY { get; set; }
    [JsonPropertyName("is_continuous")] public bool? IsContinuous { get; set; }
    [JsonPropertyName("scroll_phase")] public uint? ScrollPhase { get; set; }
    [JsonPropertyName("momentum_phase")] public uint? MomentumPhase { get; set; }
    [JsonPropertyName("key_code")] public uint? KeyCode { get; set; }
    [JsonPropertyName("is_down")] public bool? IsDown { get; set; }
    [JsonPropertyName("is_repeat")] public bool? IsRepeat { get; set; }
    [JsonPropertyName("text")] public string? Text { get; set; }
    [JsonPropertyName("quality_mode")] public uint? QualityMode { get; set; }
    [JsonPropertyName("max_long_edge")] public uint? MaxLongEdge { get; set; }
    [JsonPropertyName("max_fps")] public uint? MaxFps { get; set; }
    [JsonPropertyName("max_bitrate_kbps")] public uint? MaxBitrateKbps { get; set; }
    [JsonPropertyName("prefer_hevc")] public bool? PreferHevc { get; set; }
    [JsonPropertyName("hevc_unsupported")] public bool? HevcUnsupported { get; set; }
    [JsonPropertyName("link_mode")] public string? LinkMode { get; set; }
    [JsonPropertyName("rtt_ms")] public uint? RttMs { get; set; }
    [JsonPropertyName("write_fps")] public uint? WriteFps { get; set; }
    [JsonPropertyName("queue_ms")] public uint? QueueMs { get; set; }
    [JsonPropertyName("write_timeouts")] public uint? WriteTimeouts { get; set; }
    [JsonPropertyName("stream_resets")] public uint? StreamResets { get; set; }
    [JsonPropertyName("idr_nudges")] public uint? IdrNudges { get; set; }
    [JsonPropertyName("remote_addr")] public string? RemoteAddr { get; set; }
    [JsonPropertyName("peer_os")] public string? PeerOs { get; set; }
    [JsonPropertyName("audio_enabled")] public bool? AudioEnabled { get; set; }
    [JsonPropertyName("mute_host")] public bool? MuteHost { get; set; }
    [JsonPropertyName("content_hash")] public string? ContentHash { get; set; }
    [JsonPropertyName("clip_kind")] public int? ClipKind { get; set; }
    [JsonPropertyName("kind")] public string? Kind { get; set; }
    [JsonPropertyName("payload_json")] public string? PayloadJson { get; set; }
    [JsonPropertyName("enabled")] public bool? Enabled { get; set; }
    [JsonPropertyName("canvas_width_pt")] public float? CanvasWidthPt { get; set; }
    [JsonPropertyName("canvas_height_pt")] public float? CanvasHeightPt { get; set; }
    [JsonPropertyName("device_pixel_ratio")] public float? DevicePixelRatio { get; set; }
    [JsonPropertyName("preferred_base_width")] public uint? PreferredBaseWidth { get; set; }
    [JsonPropertyName("device_kind")] public string? DeviceKind { get; set; }
    [JsonPropertyName("target_window_id")] public uint? TargetWindowId { get; set; }
    [JsonPropertyName("font_zoom_delta")] public int? FontZoomDelta { get; set; }
    [JsonPropertyName("has_default_zoom_override")] public bool? HasDefaultZoomOverride { get; set; }
    [JsonPropertyName("default_zoom_steps")] public int? DefaultZoomSteps { get; set; }
    [JsonPropertyName("height_overflow_policy")] public uint? HeightOverflowPolicy { get; set; }
    [JsonPropertyName("defer_restore_until_disconnect")] public bool? DeferRestoreUntilDisconnect { get; set; }
    [JsonPropertyName("has_disconnect_grace_override")] public bool? HasDisconnectGraceOverride { get; set; }
    [JsonPropertyName("disconnect_grace_secs")] public uint? DisconnectGraceSecs { get; set; }
    [JsonPropertyName("force_restore_all")] public bool? ForceRestoreAll { get; set; }
    [JsonPropertyName("include_installed")] public bool? IncludeInstalled { get; set; }
    [JsonPropertyName("action")] public int? Action { get; set; }
    [JsonPropertyName("pid")] public uint? Pid { get; set; }
}

public sealed class NativeWindowJsonItem
{
    [JsonPropertyName("window_id")] public ulong WindowId { get; set; }
    [JsonPropertyName("bundle_id")] public string BundleId { get; set; } = string.Empty;
    [JsonPropertyName("app_name")] public string AppName { get; set; } = string.Empty;
    [JsonPropertyName("title")] public string Title { get; set; } = string.Empty;
}

public sealed class WatchPinsSnapshotExt
{
    [JsonPropertyName("supportsVirtualDisplay")] public bool SupportsVirtualDisplay => false;
    [JsonPropertyName("allowControl")] public bool AllowControl { get; set; }
    [JsonPropertyName("pins")] public List<object> Pins { get; set; } = new();
    [JsonPropertyName("hostScreenLocked")] public bool HostScreenLocked { get; set; }
    [JsonPropertyName("keepAwakeActive")] public bool KeepAwakeActive { get; set; }
}

public sealed class AgentHookSessionWireDto
{
    [JsonPropertyName("session_id")] public string SessionId { get; set; } = string.Empty;
    [JsonPropertyName("agent")] public string Agent { get; set; } = string.Empty;
    [JsonPropertyName("agent_name")] public string AgentName { get; set; } = string.Empty;
    [JsonPropertyName("project_name")] public string ProjectName { get; set; } = string.Empty;
    [JsonPropertyName("session_title")] public string SessionTitle { get; set; } = string.Empty;
    [JsonPropertyName("cwd")] public string Cwd { get; set; } = string.Empty;
    [JsonPropertyName("phase")] public string Phase { get; set; } = string.Empty;
    [JsonPropertyName("headline")] public string Headline { get; set; } = string.Empty;
    [JsonPropertyName("detail")] public string Detail { get; set; } = string.Empty;
    [JsonPropertyName("markdown_body")] public string MarkdownBody { get; set; } = string.Empty;
    [JsonPropertyName("updated_at_ms")] public long UpdatedAtMs { get; set; }
}

public sealed class AgentHooksFeedExt
{
    [JsonPropertyName("sessions")] public List<AgentHookSessionWireDto> Sessions { get; set; } = new();
}

public sealed class AgentVoiceReplyExt
{
    [JsonPropertyName("session_id")] public string SessionId { get; set; } = string.Empty;
    [JsonPropertyName("agent")] public string Agent { get; set; } = string.Empty;
    [JsonPropertyName("text")] public string Text { get; set; } = string.Empty;
    [JsonPropertyName("submit")] public bool Submit { get; set; }
    [JsonPropertyName("source")] public string Source { get; set; } = "voice_draft";
}

public sealed class PrivacyStateExt
{
    [JsonPropertyName("privacyEnabled")] public bool PrivacyEnabled { get; set; }
    [JsonPropertyName("lockOnExit")] public bool LockOnExit { get; set; }
    [JsonPropertyName("message")] public string Message { get; set; } = string.Empty;
}

public sealed class AdaptStateExt
{
    [JsonPropertyName("pinId")] public string? PinId { get; set; }
    [JsonPropertyName("bundleId")] public string BundleId { get; set; } = string.Empty;
    [JsonPropertyName("profile")] public string Profile { get; set; } = "generic";
    [JsonPropertyName("useVirtualDisplay")] public bool UseVirtualDisplay { get; set; }
    [JsonPropertyName("splitPaneRatio")] public double? SplitPaneRatio { get; set; }
    [JsonPropertyName("recommendedGesturePreset")] public string RecommendedGesturePreset { get; set; } = "trackpad";
    [JsonPropertyName("mobileStageFitActive")] public bool MobileStageFitActive { get; set; }
    [JsonPropertyName("supportsMobileStageFit")] public bool SupportsMobileStageFit { get; set; }
    [JsonPropertyName("adaptStatus")] public string? AdaptStatus { get; set; }
    [JsonPropertyName("zoomSupported")] public bool? ZoomSupported { get; set; }
    [JsonPropertyName("recommendedSplitFocus")] public string? RecommendedSplitFocus { get; set; }
    [JsonPropertyName("actualWindowWidth")] public double? ActualWindowWidth { get; set; }
    [JsonPropertyName("actualWindowHeight")] public double? ActualWindowHeight { get; set; }
    [JsonPropertyName("adaptReason")] public string? AdaptReason { get; set; }
}

public sealed class PreviewTarget
{
    [JsonPropertyName("windowId")] public uint WindowId { get; set; }
    [JsonPropertyName("pid")] public uint Pid { get; set; }
}

public sealed class IncomingDingPinExt
{
    [JsonPropertyName("requestId")] public string? RequestId { get; set; }
    [JsonPropertyName("previewTargets")] public PreviewTarget[]? PreviewTargets { get; set; }
    [JsonPropertyName("windowId")] public uint? WindowId { get; set; }
    [JsonPropertyName("enabled")] public bool? Enabled { get; set; }
    [JsonPropertyName("lockOnExit")] public bool? LockOnExit { get; set; }
    [JsonPropertyName("bundleId")] public string? BundleId { get; set; }
    [JsonPropertyName("pid")] public uint? Pid { get; set; }
    [JsonPropertyName("action")] public int? Action { get; set; }
    [JsonPropertyName("includeInstalled")] public bool? IncludeInstalled { get; set; }
}

public sealed class WindowTopologyDto
{
    [JsonPropertyName("window_id")] public uint WindowId { get; set; }
    [JsonPropertyName("bundle_id")] public string BundleId { get; set; } = string.Empty;
    [JsonPropertyName("parent_window_id")] public uint ParentWindowId { get; set; }
    [JsonPropertyName("kind")] public int Kind { get; set; }
    [JsonPropertyName("rel_x")] public float RelX { get; set; }
    [JsonPropertyName("rel_y")] public float RelY { get; set; }
    [JsonPropertyName("width")] public float Width { get; set; }
    [JsonPropertyName("height")] public float Height { get; set; }
    [JsonPropertyName("title")] public string Title { get; set; } = string.Empty;
    [JsonPropertyName("icon_png_b64")] public string? IconPngB64 { get; set; }
}

public sealed class AppWindowBriefDto
{
    [JsonPropertyName("window_id")] public uint WindowId { get; set; }
    [JsonPropertyName("title")] public string Title { get; set; } = string.Empty;
    [JsonPropertyName("is_minimized")] public bool IsMinimized { get; set; }
    [JsonPropertyName("is_fullscreen")] public bool IsFullscreen { get; set; }
    [JsonPropertyName("location_hint")] public string LocationHint { get; set; } = string.Empty;
}

public sealed class RemoteAppSummaryDto
{
    [JsonPropertyName("bundle_id")] public string BundleId { get; set; } = string.Empty;
    [JsonPropertyName("name")] public string Name { get; set; } = string.Empty;
    [JsonPropertyName("pid")] public uint Pid { get; set; }
    [JsonPropertyName("window_count")] public uint WindowCount { get; set; }
    [JsonPropertyName("icon_png_b64")] public string? IconPngB64 { get; set; }
    [JsonPropertyName("is_installed_only")] public bool IsInstalledOnly { get; set; }
    [JsonPropertyName("mru_rank")] public uint MruRank { get; set; }
    [JsonPropertyName("windows")] public List<AppWindowBriefDto> Windows { get; set; } = new();
    [JsonPropertyName("english_name")] public string EnglishName { get; set; } = string.Empty;
    [JsonPropertyName("cannot_quit")] public bool CannotQuit { get; set; }
    [JsonPropertyName("zoom_steps")] public int ZoomSteps { get; set; }
    [JsonPropertyName("is_zoomable")] public bool IsZoomable { get; set; }
}
