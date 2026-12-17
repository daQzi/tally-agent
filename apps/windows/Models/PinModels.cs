using System;
using System.Collections.Generic;

namespace DingPin.Windows.Models;

public sealed class CandidateWindowInfo
{
    public ulong WindowId { get; set; }
    public string BundleId { get; set; } = string.Empty;
    public string AppName { get; set; } = string.Empty;
    public string Title { get; set; } = string.Empty;
    public bool AlreadyPinned { get; set; }
}

public sealed class WatchRuleConfig
{
    public bool ErrorAnomalyEnabled { get; set; } = true;
    public bool AwaitingConfirmationEnabled { get; set; } = true;
    public bool NumericOrKeywordEnabled { get; set; } = false;
    public string Keyword { get; set; } = string.Empty;
    public bool IdleCompletionEnabled { get; set; } = false;
    public bool AiVisionEnabled { get; set; } = false;
    public string AiPrompt { get; set; } = string.Empty;
    public string StrategyPreset { get; set; } = "agentSupervisor";

    public bool HasAnyActiveRule =>
        ErrorAnomalyEnabled || AwaitingConfirmationEnabled || NumericOrKeywordEnabled || IdleCompletionEnabled || AiVisionEnabled;
}

public enum PinDisplayMode
{
    Floating,
    Clothesline,
    Background
}

public sealed class WatchTimelineItem
{
    public string Id { get; set; } = Guid.NewGuid().ToString();
    public string Kind { get; set; } = "rule";
    public string TimeText { get; set; } = DateTime.Now.ToString("HH:mm");
    public string Headline { get; set; } = string.Empty;
    public string Summary { get; set; } = string.Empty;
    public string? Markdown { get; set; }
    public string Severity { get; set; } = "info";
    public string? ImageBase64 { get; set; }
    public string? Evidence { get; set; }
    internal string? Activity { get; init; }
    internal DateTime? ObservedAtUtc { get; init; }
    internal bool Unread { get; set; }
    internal bool Private { get; set; }
    internal bool UsesSpeech { get; set; }
    internal bool Isolated { get; set; }
    internal string? BotProfileId { get; init; }
    internal Guid? BotRecordId { get; init; }
}

public sealed class PinSession
{
    internal bool ObservationOnly { get; set; }
    public string Id { get; set; } = Guid.NewGuid().ToString();
    public ulong WindowHandle { get; set; }
    public string BundleId { get; set; } = string.Empty;
    public string AppName { get; set; } = string.Empty;
    public string Title { get; set; } = string.Empty;
    public bool IsWatching { get; set; }
    public string Focus { get; set; } = "";
    public bool FocusPaused { get; set; }
    public string? PreviousFocus { get; set; }
    public string WorkspaceStatus { get; set; } = "";
    public string LastConclusion { get; set; } = "";
    public bool Analyzing { get; set; }
    public bool Replying { get; set; }
    internal int Revision, ReplyId;
    internal bool CheckPending, Dirty, FirstFrame = true, FirstSpeech = true;
    internal DateTime LastCheck;
    internal DateTime? WorkspaceStartedAt;
    internal string Speech = "", FinalSpeech = "";
    internal bool FinalSpeechPrivate, CompletionReported;
    internal string LiveTask = "仅转写", ReplyTrigger = "手动接话", CallName = "", Notes = "", Suggestion = "";
    internal string LastQuestion = "", LastMatch = "";
    internal int SuggestionId, Misses;
    internal bool Reading;
    internal ulong LastReadHash;
    internal DateTime LastQuestionAt;
    internal string[] Materials = [];
    internal Dictionary<string, string> MaterialIds = new();
    internal HashSet<string> Excluded = [];
    internal bool AgentSelected, EndOnly;
    internal string[] ActiveMaterials => MaterialIds.Where(p => !Excluded.Contains(p.Key)).Select(p => p.Value).ToArray();
    internal string? ListenConflict, ReferenceId;
    internal DateTime FrameConfirmedAt;
    public bool IsListening { get; set; } = false;
    public int UnreadAlertCount { get; set; } = 0;
    public string StateLabel { get; set; } = "Watching";
    public string? LastThumbnailBase64 { get; set; }
    public int ThumbWidth { get; set; }
    public int ThumbHeight { get; set; }
    public ulong LastFrameHash { get; set; }
    public DateTime LastMotionAtUtc { get; set; } = DateTime.UtcNow;
    public PinDisplayMode DisplayMode { get; set; } = PinDisplayMode.Floating;
    public double? ClotheslinePositionT { get; set; }
    public WatchRuleConfig WatchRule { get; set; } = new();
    public List<WatchTimelineItem> Timeline { get; } = new();
}

public sealed record ListenTranscriptEntry
{
    public string Id { get; set; } = Guid.NewGuid().ToString();
    public string Speaker { get; set; } = "Remote";
    public string Text { get; set; } = string.Empty;
    public bool IsFinal { get; set; } = true;
    public double ElapsedSeconds { get; set; }
}

public sealed record ListenCopilotCard
{
    public string Id { get; set; } = Guid.NewGuid().ToString();
    public string QuestionSummary { get; set; } = string.Empty;
    public string MarkdownAnswer { get; set; } = string.Empty;
    public string ProviderLabel { get; set; } = "Tally AI";
    public bool IsStreaming { get; set; } = false;
}

public sealed record ListenSessionModel
{
    public string PinId { get; set; } = string.Empty;
    public bool IsStandalone { get; set; } = false;
    public string AppName { get; set; } = "Tally";
    public string Title { get; set; } = string.Empty;
    public bool IsListening { get; set; } = false;
    public DateTime StartedAtUtc { get; set; } = DateTime.UtcNow;
    public bool MicEnabled { get; set; } = false;
    public bool AutoAnswerEnabled { get; set; } = false;
    public string ActiveModeId { get; set; } = "meeting";
    public string ActiveModeName { get; set; } = "Meeting";
    public List<ListenTranscriptEntry> Entries { get; init; } = new();
    public List<ListenCopilotCard> Cards { get; init; } = new();
}
