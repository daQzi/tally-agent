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
    [JsonPropertyName("coord_url")] public string CoordUrl { get; set; } = string.Empty;
    [JsonPropertyName("relay_url")] public string RelayUrl { get; set; } = string.Empty;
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

public sealed class CompanionPinSummaryDto
{
    [JsonPropertyName("id")] public string Id { get; set; } = string.Empty;
    [JsonPropertyName("appName")] public string AppName { get; set; } = string.Empty;
    [JsonPropertyName("title")] public string Title { get; set; } = string.Empty;
    [JsonPropertyName("bundleID")] public string BundleId { get; set; } = string.Empty;
    [JsonPropertyName("windowId")] public uint WindowId { get; set; }
    [JsonPropertyName("profile")] public string Profile { get; set; } = "generic";
    [JsonPropertyName("profileLabel")] public string ProfileLabel { get; set; } = "Window";
    [JsonPropertyName("stateLabel")] public string StateLabel { get; set; } = string.Empty;
    [JsonPropertyName("sourceKind")] public string SourceKind { get; set; } = "window";
    [JsonPropertyName("isFullDesktop")] public bool IsFullDesktop { get; set; }
    [JsonPropertyName("isWatching")] public bool IsWatching { get; set; }
    [JsonPropertyName("isListening")] public bool IsListening { get; set; }
    [JsonPropertyName("alertHeadline")] public string? AlertHeadline { get; set; }
    [JsonPropertyName("alertSummary")] public string? AlertSummary { get; set; }
    [JsonPropertyName("unreadAlertCount")] public int UnreadAlertCount { get; set; }
}

public sealed class SkillOptionDto
{
    [JsonPropertyName("id")] public string Id { get; set; } = string.Empty;
    [JsonPropertyName("name")] public string Name { get; set; } = string.Empty;
    [JsonPropertyName("badge")] public string Badge { get; set; } = string.Empty;
    [JsonPropertyName("summary")] public string Summary { get; set; } = string.Empty;
}

public sealed class QuickChipDto
{
    [JsonPropertyName("id")] public string Id { get; set; } = string.Empty;
    [JsonPropertyName("label")] public string Label { get; set; } = string.Empty;
    [JsonPropertyName("actionKind")] public string ActionKind { get; set; } = string.Empty;
}

public sealed class WatchTimelineDto
{
    [JsonPropertyName("timestampMs")] public long? TimestampMs { get; set; }
    [JsonPropertyName("activity")] public string? Activity { get; set; }
    [JsonPropertyName("unread")] public bool Unread { get; set; }
    [JsonPropertyName("evidence")] public string? Evidence { get; set; }
    [JsonPropertyName("id")] public string Id { get; set; } = string.Empty;
    [JsonPropertyName("kind")] public string Kind { get; set; } = string.Empty;
    [JsonPropertyName("timeText")] public string TimeText { get; set; } = string.Empty;
    [JsonPropertyName("headline")] public string Headline { get; set; } = string.Empty;
    [JsonPropertyName("summary")] public string Summary { get; set; } = string.Empty;
    [JsonPropertyName("markdown")] public string? Markdown { get; set; }
    [JsonPropertyName("severity")] public string Severity { get; set; } = "info";
    [JsonPropertyName("imageBase64")] public string? ImageBase64 { get; set; }
}

public sealed class WatchRuleStateDto
{
    [JsonPropertyName("live")] public LiveWorkspaceDto? Live { get; set; }
    [JsonPropertyName("focus")] public string Focus { get; set; } = "";
    [JsonPropertyName("focusPaused")] public bool FocusPaused { get; set; }
    [JsonPropertyName("canUndoFocus")] public bool CanUndoFocus { get; set; }
    [JsonPropertyName("canSwitchListen")] public bool CanSwitchListen { get; set; }
    [JsonPropertyName("workspaceStatus")] public string WorkspaceStatus { get; set; } = "";
    [JsonPropertyName("isReplying")] public bool IsReplying { get; set; }
    [JsonPropertyName("analyzing")] public bool Analyzing { get; set; }
    [JsonPropertyName("errorAnomalyEnabled")] public bool ErrorAnomalyEnabled { get; set; }
    [JsonPropertyName("awaitingConfirmationEnabled")] public bool AwaitingConfirmationEnabled { get; set; }
    [JsonPropertyName("numericOrKeywordEnabled")] public bool NumericOrKeywordEnabled { get; set; }
    [JsonPropertyName("keyword")] public string Keyword { get; set; } = string.Empty;
    [JsonPropertyName("idleCompletionEnabled")] public bool IdleCompletionEnabled { get; set; }
    [JsonPropertyName("aiVisionEnabled")] public bool AiVisionEnabled { get; set; }
    [JsonPropertyName("aiPrompt")] public string AiPrompt { get; set; } = string.Empty;
    [JsonPropertyName("hasAnyActiveRule")] public bool HasAnyActiveRule { get; set; }
    [JsonPropertyName("strategyPreset")] public string StrategyPreset { get; set; } = "agentSupervisor";
    [JsonPropertyName("watchSkillName")] public string WatchSkillName { get; set; } = string.Empty;
    [JsonPropertyName("watchSkillAutoMatched")] public bool WatchSkillAutoMatched { get; set; }
    [JsonPropertyName("categoryBadge")] public string CategoryBadge { get; set; } = string.Empty;
    [JsonPropertyName("availableWatchSkills")] public List<SkillOptionDto> AvailableWatchSkills { get; set; } = new();
    [JsonPropertyName("watchQuickChips")] public List<QuickChipDto> WatchQuickChips { get; set; } = new();
    [JsonPropertyName("timelineItems")] public List<WatchTimelineDto> TimelineItems { get; set; } = new();
}

public sealed class LiveWorkspaceDto
{
    [JsonPropertyName("bot")] public BotLiveDto? Bot { get; set; }
    [JsonPropertyName("task")] public string TaskName { get; set; } = "仅转写";
    [JsonPropertyName("trigger")] public string Trigger { get; set; } = "手动接话";
    [JsonPropertyName("name")] public string Name { get; set; } = "";
    [JsonPropertyName("endOnly")] public bool EndOnly { get; set; }
    [JsonPropertyName("agent")] public bool Agent { get; set; }
    [JsonPropertyName("shared")] public bool Shared { get; set; }
    [JsonPropertyName("prompt")] public string Prompt { get; set; } = "";
    [JsonPropertyName("suggestion")] public string Suggestion { get; set; } = "";
    [JsonPropertyName("notes")] public string Notes { get; set; } = "";
    [JsonPropertyName("evidence")] public string Evidence { get; set; } = "";
    [JsonPropertyName("skills")] public string[] Skills { get; set; } = ["会议纪要", "提取待办", "终端排错"];
    [JsonPropertyName("materials")] public Dictionary<string, string> Materials { get; set; } = new();
    [JsonPropertyName("excluded")] public string[] Excluded { get; set; } = [];
}

public sealed record FollowStatusDto(
    [property: JsonPropertyName("id")] string Id,
    [property: JsonPropertyName("bundleID")] string BundleId,
    [property: JsonPropertyName("appName")] string AppName,
    [property: JsonPropertyName("template")] string Template,
    [property: JsonPropertyName("paused")] bool Paused,
    [property: JsonPropertyName("canRequest")] bool CanRequest);

public sealed class WatchPinsSnapshotExt
{
    [JsonPropertyName("supportsVirtualDisplay")] public bool SupportsVirtualDisplay => false;
    [JsonPropertyName("allowControl")] public bool AllowControl { get; set; }
    [JsonPropertyName("pins")] public List<CompanionPinSummaryDto> Pins { get; set; } = new();
    [JsonPropertyName("follows")] public FollowStatusDto[] Follows { get; set; } = [];
    [JsonPropertyName("watchRules")] public Dictionary<string, WatchRuleStateDto> WatchRules { get; set; } = new();
    [JsonPropertyName("hostScreenLocked")] public bool HostScreenLocked { get; set; }
    [JsonPropertyName("keepAwakeActive")] public bool KeepAwakeActive { get; set; }
}

public sealed class RemotePinThumbnailDto
{
    [JsonPropertyName("pinId")] public string PinId { get; set; } = string.Empty;
    [JsonPropertyName("imageBase64")] public string ImageBase64 { get; set; } = string.Empty;
    [JsonPropertyName("width")] public int Width { get; set; }
    [JsonPropertyName("height")] public int Height { get; set; }
    [JsonPropertyName("updatedAtMs")] public ulong UpdatedAtMs { get; set; }
}

public sealed class WatchThumbnailsExt
{
    [JsonPropertyName("thumbnails")] public List<RemotePinThumbnailDto> Thumbnails { get; set; } = new();
}

public sealed class CandidateWindowDto
{
    [JsonPropertyName("windowId")] public uint WindowId { get; set; }
    [JsonPropertyName("bundleId")] public string BundleId { get; set; } = string.Empty;
    [JsonPropertyName("appName")] public string AppName { get; set; } = string.Empty;
    [JsonPropertyName("title")] public string Title { get; set; } = string.Empty;
    [JsonPropertyName("iconBase64")] public string? IconBase64 { get; set; }
    [JsonPropertyName("alreadyPinned")] public bool AlreadyPinned { get; set; }
}

public sealed class WatchCandidatesExt
{
    [JsonPropertyName("windows")] public List<CandidateWindowDto> Windows { get; set; } = new();
}

public sealed class WatchPinCreatedExt
{
    [JsonPropertyName("pinId")] public string PinId { get; set; } = string.Empty;
}

public sealed class WatchAlertPushExt
{
    [JsonPropertyName("alertId")] public string AlertId { get; set; } = string.Empty;
    [JsonPropertyName("pinId")] public string PinId { get; set; } = string.Empty;
    [JsonPropertyName("appName")] public string AppName { get; set; } = string.Empty;
    [JsonPropertyName("bundleId")] public string BundleId { get; set; } = string.Empty;
    [JsonPropertyName("headline")] public string Headline { get; set; } = string.Empty;
    [JsonPropertyName("summary")] public string Summary { get; set; } = string.Empty;
    [JsonPropertyName("severity")] public string Severity { get; set; } = "warning";
    [JsonPropertyName("timestampMs")] public ulong TimestampMs { get; set; }
    [JsonPropertyName("thumbnailBase64")] public string? ThumbnailBase64 { get; set; }
    [JsonPropertyName("deviceCode")] public string? DeviceCode { get; set; }
    [JsonPropertyName("agentKind")] public string? AgentKind { get; set; }
    [JsonPropertyName("deepLink")] public string? DeepLink { get; set; }
}

public sealed class ListenTranscriptDto
{
    [JsonPropertyName("id")] public string Id { get; set; } = string.Empty;
    [JsonPropertyName("speaker")] public string Speaker { get; set; } = string.Empty;
    [JsonPropertyName("text")] public string Text { get; set; } = string.Empty;
    [JsonPropertyName("isFinal")] public bool IsFinal { get; set; }
    [JsonPropertyName("elapsedSeconds")] public double ElapsedSeconds { get; set; }
}

public sealed class ListenCardDto
{
    [JsonPropertyName("id")] public string Id { get; set; } = string.Empty;
    [JsonPropertyName("questionSummary")] public string QuestionSummary { get; set; } = string.Empty;
    [JsonPropertyName("markdownAnswer")] public string MarkdownAnswer { get; set; } = string.Empty;
    [JsonPropertyName("providerLabel")] public string ProviderLabel { get; set; } = string.Empty;
    [JsonPropertyName("isStreaming")] public bool IsStreaming { get; set; }
}

public sealed class ListenSessionSummaryDto
{
    [JsonPropertyName("pinId")] public string PinId { get; set; } = string.Empty;
    [JsonPropertyName("isStandalone")] public bool IsStandalone { get; set; }
    [JsonPropertyName("appName")] public string AppName { get; set; } = string.Empty;
    [JsonPropertyName("title")] public string Title { get; set; } = string.Empty;
    [JsonPropertyName("isListening")] public bool IsListening { get; set; }
    [JsonPropertyName("elapsedClockText")] public string ElapsedClockText { get; set; } = "00:00";
    [JsonPropertyName("statusBanner")] public string StatusBanner { get; set; } = string.Empty;
    [JsonPropertyName("entries")] public List<ListenTranscriptDto> Entries { get; set; } = new();
    [JsonPropertyName("activeWindowPartial")] public string? ActiveWindowPartial { get; set; }
    [JsonPropertyName("activeMicPartial")] public string? ActiveMicPartial { get; set; }
    [JsonPropertyName("cards")] public List<ListenCardDto> Cards { get; set; } = new();
}

public sealed class ListenMetaDto
{
    [JsonPropertyName("micEnabled")] public bool MicEnabled { get; set; }
    [JsonPropertyName("autoAnswerEnabled")] public bool AutoAnswerEnabled { get; set; }
    [JsonPropertyName("activeModeId")] public string ActiveModeId { get; set; } = "meeting";
    [JsonPropertyName("activeModeName")] public string ActiveModeName { get; set; } = "Meeting";
    [JsonPropertyName("availableModes")] public List<SkillOptionDto> AvailableModes { get; set; } = new();
    [JsonPropertyName("quickChips")] public List<QuickChipDto> QuickChips { get; set; } = new();
    [JsonPropertyName("capturedFrameCount")] public int CapturedFrameCount { get; set; }
}

public sealed class ListenStateExt
{
    [JsonPropertyName("activeListenPinId")] public string? ActiveListenPinId { get; set; }
    [JsonPropertyName("listenSessions")] public List<ListenSessionSummaryDto> ListenSessions { get; set; } = new();
    [JsonPropertyName("listenMeta")] public Dictionary<string, ListenMetaDto> ListenMeta { get; set; } = new();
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
    [JsonPropertyName("keyword")] public string? Keyword { get; set; }
    [JsonPropertyName("entryId")] public string? EntryId { get; set; }
    [JsonPropertyName("entryIds")] public string[]? EntryIds { get; set; }
    [JsonPropertyName("botId")] public string? BotId { get; set; }
    [JsonPropertyName("pinId")] public string? PinId { get; set; }
    [JsonPropertyName("windowId")] public uint? WindowId { get; set; }
    [JsonPropertyName("enabled")] public bool? Enabled { get; set; }
    [JsonPropertyName("lockOnExit")] public bool? LockOnExit { get; set; }
    [JsonPropertyName("errorAnomalyEnabled")] public bool? ErrorAnomalyEnabled { get; set; }
    [JsonPropertyName("awaitingConfirmationEnabled")] public bool? AwaitingConfirmationEnabled { get; set; }
    [JsonPropertyName("idleCompletionEnabled")] public bool? IdleCompletionEnabled { get; set; }
    [JsonPropertyName("aiVisionEnabled")] public bool? AiVisionEnabled { get; set; }
    [JsonPropertyName("aiPrompt")] public string? AiPrompt { get; set; }
    [JsonPropertyName("question")] public string? Question { get; set; }
    [JsonPropertyName("newName")] public string? NewName { get; set; }
    [JsonPropertyName("micEnabled")] public bool? MicEnabled { get; set; }
    [JsonPropertyName("autoAnswerEnabled")] public bool? AutoAnswerEnabled { get; set; }
    [JsonPropertyName("attachFrame")] public bool? AttachFrame { get; set; }
    [JsonPropertyName("setAsGoal")] public bool? SetAsGoal { get; set; }
    [JsonPropertyName("skillId")] public string? SkillId { get; set; }
    [JsonPropertyName("actionKind")] public string? ActionKind { get; set; }
    [JsonPropertyName("targetWidth")] public int? TargetWidth { get; set; }
    [JsonPropertyName("targetHeight")] public int? TargetHeight { get; set; }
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
