namespace DingPin.Windows.Models;

public sealed class AppSettings
{
    public string LanguageCode { get; set; } = "system";
    public string UpdateChannel { get; set; } = "stable";
    public AppAppearanceMode AppearanceMode { get; set; } = AppAppearanceMode.System;
    public ThemePalettePreset ThemePreset { get; set; } = ThemePalettePreset.CloudAzure;
    public bool LaunchAtLogin { get; set; } = false;
    public bool HideInScreenShare { get; set; } = false;
    public bool CapsuleVisible { get; set; } = true;
    public bool CapsuleAutoTuck { get; set; } = true;
    public string CapsuleDockEdge { get; set; } = "top";
    public double CapsuleDockRatio { get; set; } = 0.5;
    public double? CapsuleFreeX { get; set; }
    public double? CapsuleFreeY { get; set; }
    public bool HasCompletedInitialSetup { get; set; } = false;
    public bool AllowRemoteControl { get; set; } = true;
    public bool AllowDingPinNetwork { get; set; } = true;
    public bool AllowTailscale { get; set; } = true;
    public bool KeepAwake { get; set; } = false;
    public bool PrivacyLockOnExit { get; set; } = false;
    public bool WatchAlertsPaused { get; set; } = false;
    public WebhookProviderKind WebhookProvider { get; set; } = WebhookProviderKind.Disabled;
    public string WebhookUrl { get; set; } = string.Empty;
    public string WebhookTelegramChatId { get; set; } = string.Empty;
    public bool HideNotificationDetails { get; set; } = false;
    public AgentHookConfig AgentHooks { get; set; } = new();
    public string SavedAccessPin { get; set; } = string.Empty;
    public bool AutoStartRemoteHost { get; set; } = false;
}
