namespace DingPin.Windows.Models;

public sealed class AppSettings
{
    public string LanguageCode { get; set; } = "system";
    public string UpdateChannel { get; set; } = "stable";
    public AppAppearanceMode AppearanceMode { get; set; } = AppAppearanceMode.System;
    public bool LaunchAtLogin { get; set; } = false;
    public bool OpenHomeOnLaunch { get; set; } = false;
    public bool HideInScreenShare { get; set; } = false;
    public bool CapsuleVisible { get; set; } = true;
    public bool CapsuleAutoTuck { get; set; } = true;
    public bool CapsuleAlertPeekEnabled { get; set; } = true;
    public int CapsuleAlertPeekSeconds { get; set; } = 3;
    public bool AutoDismissAlertsOnFocus { get; set; } = true;
    public DateTime? AlertsMutedUntilUtc { get; set; }
    public string CapsuleDockEdge { get; set; } = "top";
    public double CapsuleDockRatio { get; set; } = 0.5;
    public double? CapsuleFreeX { get; set; }
    public double? CapsuleFreeY { get; set; }
    public bool HasCompletedInitialSetup { get; set; } = false;
    public bool AllowRemoteControl { get; set; } = true;
    public bool AllowRemoteFiles { get; set; } = true;
    public bool AllowRemoteTerminal { get; set; } = true;
    public bool AllowUnlimitedDirectQuality { get; set; } = false;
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
