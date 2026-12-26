using DingPin.Windows.Services.Viewport;
using System.Text.Json;
using DingPin.Windows.Services;

static void Check(bool ok, string message)
{
    if (!ok) throw new InvalidOperationException(message);
}

var link = new LanVideoBudget();
Check(link.Update(12, false, 0).Fps == 60, "Cold start must not assume 120 Hz");
Check(link.Update(12, false, 3000).Fps == 120, "Healthy LAN");
Check(link.Update(12, true, 3100) == (60, 16000), "Backlog despite low RTT");
Check(link.Update(65, false, 3200) == (45, 10000), "Slow LAN");
Check(link.Update(320, false, 3500) == (30, 6000), "Stalled LAN");
Check(link.Update(10, false, 4000).Fps == 30, "Ignore a short recovery");
Check(link.Update(305, false, 5000).Fps == 30, "Stall resets recovery");
Check(link.Update(90, false, 6000).Fps == 30, "Still holding");
Check(link.Update(12, false, 9000).Fps == 60, "One fast sample after a stall");
Check(link.Update(12, false, 12000).Fps == 120, "Stable recovery");

var encoder = new HighRefreshGuard();
for (var tick = 0; tick < 120; tick++)
    Check(!encoder.ShouldBackOff(120, tick % 5 != 4), "Timely frames interrupt a run of missed deadlines");
for (var tick = 0; tick < 4; tick++) Check(!encoder.ShouldBackOff(120, true), "Transient load");
Check(encoder.ShouldBackOff(120, true), "Encoder is consistently late");
for (var tick = 0; tick < 30; tick++) Check(!encoder.ShouldBackOff(60, true), "Already at 60 Hz");
var watchdog = new EncoderOutputWatchdog();
watchdog.Started(0);
Check(watchdog.Observe(false, false, 1999) == EncoderOutputAction.Continue, "Allow encoder startup");
Check(watchdog.Observe(false, false, 2000) == EncoderOutputAction.Rebuild, "Silent startup rebuilds");
watchdog.Started(2000);
Check(watchdog.Observe(false, false, 4000) == EncoderOutputAction.Rebuild, "Second recovery");
watchdog.Started(4000);
Check(watchdog.Observe(false, false, 6000) == EncoderOutputAction.Failed, "Bound repeated failure");
Check(watchdog.Observe(true, true, 6100) == EncoderOutputAction.Continue, "Output resets failures");
Check(watchdog.Observe(false, true, 10000) == EncoderOutputAction.Continue, "Idle time is not an encode failure");
Check(watchdog.Observe(false, true, 10499) == EncoderOutputAction.Continue, "Brief stall");
Check(watchdog.Observe(false, true, 10500) == EncoderOutputAction.Rebuild, "Recover a live stall");
watchdog.Started(10500);
Check(watchdog.Observe(true, true, 10510) == EncoderOutputAction.Continue, "Recovered first frame");
Check(watchdog.Observe(false, true, 11000) == EncoderOutputAction.Continue, "New stall has its own deadline");
Check(watchdog.Observe(false, true, 11500) == EncoderOutputAction.Rebuild, "Recovery budget was reset");

var relay = new RelayVideoBudget();
Check(relay.Update(35) == (60, 5500), "Healthy relay tier");
Check(relay.Update(65) == (45, 4000), "Mid relay tier");
Check(relay.Update(50) == (45, 4000), "Relay hysteresis holds 45fps until 22ms below entry");
Check(relay.Update(37) == (60, 5500), "Relay recovers cleanly below hysteresis margin");
Check(relay.Update(210) == (24, 1800), "Elevated relay tier");
Check(relay.Update(290) == (18, 1300), "Severe relay tier");
Console.WriteLine("Remote video replay: LAN congestion, relay hysteresis, recovery, encoder pacing and output watchdog passed.");

using var layouts = JsonDocument.Parse(File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "window-layout-cases.json")));
foreach (var item in layouts.RootElement.GetProperty("requests").EnumerateArray())
{
    var seq = new LayoutSequence();
    var request = LayoutRequest.Parse(item.GetProperty("request").GetRawText())!;
    if (request.LayoutSessionId == "test") request = request with { LayoutSessionId = seq.Session };
    var expected = item.GetProperty("windows").GetString();
    Check(seq.Accept(request, 123, true) == expected, item.ToString());
    if (expected != "apply") continue;
    Check(seq.Accept(request, 123, true) == "replay", "Duplicate must not overwrite baseline");
    Check(seq.Accept(request, 123, false) == "permission_denied", "Revoke control");
    Check(seq.Accept(request with { RequestId = "another" }, 123, true) == "superseded", "Late intent");
    seq.Retire();
    Check(seq.Accept(request, 123, true) == "stale_target", "Reused window after retirement");
}
Console.WriteLine("Window layout replay passed");

var focusedQuiet = AlertPresenceRouter.Route(
    new PresenceSnapshot(false, 2, true, false, 45, AlwaysExternalPush: false, AlertsPaused: false),
    allowRemote: true,
    externalPushConfigured: true);
Check(focusedQuiet == AlertRoutingDecision.Silent, "Focused window without always-external stays silent");

var focusedPush = AlertPresenceRouter.Route(
    new PresenceSnapshot(false, 2, true, false, 45, AlwaysExternalPush: true, AlertsPaused: false),
    allowRemote: true,
    externalPushConfigured: true);
Check(!focusedPush.ShowDesktopBanner && !focusedPush.UpdateCapsuleAndDock && focusedPush.PushOnlineMobile && focusedPush.DispatchExternalWebhook,
    "Focused window with AlwaysExternalPush forwards mobile/external push without local desktop noise");
Console.WriteLine("AlertPresenceRouter checks passed");
