namespace DingPin.Windows.Services;

internal sealed record PresenceSnapshot(
    bool IsScreenLocked,
    double IdleSeconds,
    bool IsTargetWindowFocused,
    bool HasConnectedMobile,
    int AwayThresholdSeconds = 45,
    bool AlwaysExternalPush = false,
    bool AlertsPaused = false);

internal sealed record AlertRoutingDecision(
    bool ShowDesktopBanner,
    bool UpdateCapsuleAndDock,
    bool PushOnlineMobile,
    bool DispatchExternalWebhook)
{
    internal static readonly AlertRoutingDecision Silent = new(false, false, false, false);
}

internal static class AlertPresenceRouter
{
    internal static AlertRoutingDecision Route(PresenceSnapshot snapshot, bool allowRemote, bool externalPushConfigured)
    {
        if (snapshot.AlertsPaused)
            return AlertRoutingDecision.Silent;

        var threshold = Math.Max(10, snapshot.AwayThresholdSeconds);
        var awayFromDesk = snapshot.IsScreenLocked || snapshot.IdleSeconds >= threshold || snapshot.HasConnectedMobile;

        if (awayFromDesk)
            return new AlertRoutingDecision(true, true, allowRemote, externalPushConfigured);

        if (snapshot.IsTargetWindowFocused)
        {
            if (snapshot.AlwaysExternalPush)
                return new AlertRoutingDecision(false, false, allowRemote, externalPushConfigured);
            return AlertRoutingDecision.Silent;
        }

        return new AlertRoutingDecision(true, true, false, externalPushConfigured && snapshot.AlwaysExternalPush);
    }
}
