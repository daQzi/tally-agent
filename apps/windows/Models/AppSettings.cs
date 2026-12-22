namespace DingPin.Windows.Models;

public enum AppLanguage
{
    System,
    ZhHans,
    En,
    ZhHant,
    Ja,
    Ko,
    De,
    Es,
    Fr,
    PtBR,
    Ru
}

public enum AppAppearanceMode
{
    System,
    Light,
    Dark
}

public enum ThemePalettePreset
{
    CloudAzure,
    GraphiteIvory,
    WarmPaper,
    EmeraldSlate
}

public enum WatchPacePreset
{
    Realtime,
    Balanced,
    PowerSaver
}

public sealed class AiProviderConfig
{
    public const string DefaultBaseUrl = "https://api.openai.com/v1";

    public string ChannelName { get; set; } = "OpenAI-Compatible";
    public string BaseUrl { get; set; } = DefaultBaseUrl;
    public string ModelName { get; set; } = "gpt-4o-mini";
}

public enum NewPinTarget
{
    Floating,
    Clothesline
}

public enum BotSidebarGroupMode
{
    ByApp = 0,
    ByProject = 1
}

public sealed class AppSettings
{
    public string LanguageCode { get; set; } = "system";
    public string UpdateChannel { get; set; } = "stable";
    public AppAppearanceMode AppearanceMode { get; set; } = AppAppearanceMode.System;
    public ThemePalettePreset ThemePreset { get; set; } = ThemePalettePreset.CloudAzure;
    public WatchPacePreset WatchPace { get; set; } = WatchPacePreset.Balanced;
    public bool LaunchAtLogin { get; set; } = false;
    public bool HideInScreenShare { get; set; } = false;
    public bool AllowRemoteControl { get; set; } = true;
    public bool AllowDingPinNetwork { get; set; } = true;
    public bool AllowTailscale { get; set; } = true;
    public bool KeepAwake { get; set; } = false;
    public bool PrivacyLockOnExit { get; set; } = false;
    public bool WatchAlertsPaused { get; set; } = false;
    public bool ClotheslineAlwaysVisible { get; set; } = true;
    public NewPinTarget DefaultNewPinTarget { get; set; } = NewPinTarget.Clothesline;
    public bool MigratedDefaultClotheslineTarget { get; set; }
    public Services.CapsuleWormPatrolPace CapsuleWormPatrolPace { get; set; } = Services.CapsuleWormPatrolPace.Off;
    public Services.CapsuleWormTrackMode CapsuleWormTrackMode { get; set; } = Services.CapsuleWormTrackMode.ThreeEdgeArch;
    public bool CapsuleWormEatApps { get; set; } = false;
    public bool CapsuleWormAlertDash { get; set; } = false;
    public int CapsuleWormHighScore { get; set; }
    public int CapsuleWormLifetimeEaten { get; set; }
    public BotSidebarGroupMode BotSidebarGroupMode { get; set; } = BotSidebarGroupMode.ByApp;
    public WebhookProviderKind WebhookProvider { get; set; } = WebhookProviderKind.Disabled;
    public string WebhookUrl { get; set; } = string.Empty;
    public string WebhookTelegramChatId { get; set; } = string.Empty;
    public bool HideNotificationDetails { get; set; } = false;
    public AgentHookConfig AgentHooks { get; set; } = new();
    public string SavedAccessPin { get; set; } = string.Empty;
    public bool AutoStartRemoteHost { get; set; } = false;
    public AiProviderConfig Ai { get; set; } = new();
    public string ListenModel { get; set; } = "qwen3";
    public string ListenHotwords { get; set; } = string.Empty;
    public string ListenMode { get; set; } = "meeting";
    public bool UseTallyCloudManagedAi { get; set; } = true;
    public bool UseTallyCloudManagedStt { get; set; } = true;
    public bool SyncLiveQaToMobile { get; set; } = true;
}
