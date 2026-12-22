using System.Text.Json;
using System.Text;
using System.Security.Cryptography;
using DingPin.Windows.Models;
using DingPin.Windows.Services;

var studio = new StudioSession();
using (var key = ECDsa.Create(ECCurve.NamedCurves.nistP256))
{
    var q = key.ExportParameters(false).Q;
    var body = JsonSerializer.Serialize(new { op = "plan", serial = 1, text = "Tests passed" });
    var signature = key.SignData(Encoding.UTF8.GetBytes($"Tally/Studio/1\n{studio.Nonce}\n{body}"), HashAlgorithmName.SHA256, DSASignatureFormat.Rfc3279DerSequence);
    var envelope = JsonSerializer.Serialize(new { key = Convert.ToBase64String(new byte[] { 4 }.Concat(q.X!).Concat(q.Y!).ToArray()), body, signature });
    if (studio.Verify(envelope.Replace("plan", "approve")) != null || studio.Verify(envelope)?.Text != "Tests passed" ||
        studio.Verify(envelope) != null || new StudioSession().Verify(envelope) != null) throw new InvalidOperationException("studio signature or replay");
}
var time = DateTime.UtcNow;
var flow = new StudioFlow(new("p", "a", "b", "passed", "raise"), "a1", "b1", time);
var success = new ObservationEvent(time.AddSeconds(1), "Codex", "Tests passed") { PinId = "a", Handled = false };
flow.Observe(success with { At = time }, time);
flow.Observe(success with { Handled = true }, time);
flow.Observe(success with { PinId = "b" }, time);
if (flow.Plan.Approval != "") throw new InvalidOperationException("wrong source or old event");
flow.Observe(success, time.AddSeconds(1));
var approval = flow.Plan.Approval;
if (approval == "" || flow.Consume(approval,"a1","b1",time.AddSeconds(91)) || flow.Consume(approval,"a1","b2",time) ||
    !flow.Consume(approval,"a1","b1",time.AddSeconds(2)) || flow.Consume(approval,"a1","b1",time.AddSeconds(2)))
    throw new InvalidOperationException("stale or duplicated approval");

var json = File.ReadAllText(Path.Combine(AppContext.BaseDirectory,"replays.json"));
var samples = JsonSerializer.Deserialize<Sample[]>(json, new JsonSerializerOptions(JsonSerializerDefaults.Web))!;
foreach (var sample in samples)
{
    var t = BotTemplate.Catalog.Single(t => t.Id == sample.Template);
    var p = new BotProfile(t.Id,t.Name,t.Purpose,t.Mode,t.Screen,t.Audio) { Keyword = sample.Keyword };
    var signals = new BotSignals();
    var observed = sample.Frames.SelectMany(frame => signals.Check(p,frame,[])).Where(line => BotSignals.Allows(sample.Focus,line));
    if (!observed.SequenceEqual(sample.Alerts)) throw new InvalidOperationException(sample.Template);
}
if (BotSignals.Allows("只在失败或确认时提醒","会话有新动态 · 修复失败")) throw new InvalidOperationException("Blue dot is not failure");

var compiled = WatchIntentSpec.Compile("看到「张三」回复或者提到延期就叫我", "messages");
if (!compiled.WantsSemanticAI || !compiled.ExtractedKeywords.Contains("张三") || !compiled.ExtractedKeywords.Contains("延期"))
    throw new InvalidOperationException("WatchIntentSpec extraction failed");
if (WatchIntentSpec.Compile("只在失败时提醒", "coding").WantsSemanticAI)
    throw new InvalidOperationException("Preset filter should not force semantic AI");
if (BotAIDecision.Parse("SILENT.")?.ShouldAlert != false || BotAIDecision.Parse("`SILENT`")?.ShouldAlert != false)
    throw new InvalidOperationException("SILENT variant should stay silent");
if (BotAIDecision.Parse("{\"shouldAlert\":true,\"confidence\":0.9,\"headline\":\"构建失败\"}")?.ShouldAlert != true)
    throw new InvalidOperationException("Structured AI decision parse failed");
if (!BrowserTitleMatcher.Matches("收件箱", "(12) 收件箱") || BrowserTitleMatcher.Matches("收件箱", "设置"))
    throw new InvalidOperationException("BrowserTitleMatcher failed");

var longLog = string.Join("\n", Enumerable.Range(1, 120).Select(i => $"log line {i}: building item_{i}"));
var contextPayload = BotObservationContext.Build(longLog, longLog + "\nAllow once? [y/n]");
if (!contextPayload.Contains("Allow once? [y/n]") || !contextPayload.Contains("[刚刚变化]"))
    throw new InvalidOperationException("BotObservationContext dropped bottom lines");

var metricTemplate = BotTemplate.Catalog.Single(t => t.Id == "metric");
var metricProfile = new BotProfile(metricTemplate.Id, metricTemplate.Name, metricTemplate.Purpose, metricTemplate.Mode, true, false) { Keyword = "错误率", Threshold = 5 };
var metricSignals = new BotSignals();
if (metricSignals.Check(metricProfile, "19:19 错误率 2.0% / 100%", []).Any()) throw new InvalidOperationException("Baseline metric unexpected");
if (!metricSignals.Check(metricProfile, "19:20 错误率 5.1% / 100%", []).SequenceEqual(["指标越界 · 5.1"]))
    throw new InvalidOperationException("Multi-number threshold failed");
if (!metricSignals.Check(metricProfile, "19:21 错误率 3.2% / 100%", []).SequenceEqual(["指标恢复 · 3.2"]))
    throw new InvalidOperationException("Multi-number recovery failed");

var hookDefaults = new AgentHookConfig();
if (!hookDefaults.AutoWatchUnpinnedSessions || !hookDefaults.NotifyOnCompletion || !hookDefaults.AutoInstallDetectedAgents || hookDefaults.DisabledAgents.Count != 0)
    throw new InvalidOperationException("AgentHookConfig defaults mismatch");
if (!AgentHookPhase.Completed.ShouldNotify(hookDefaults.NotifyOnCompletion) ||
    AgentHookPhase.Completed.ShouldNotify(false) ||
    !AgentHookPhase.NeedsAttention.ShouldNotify(false))
    throw new InvalidOperationException("Completion gating failed");

var claudeStopLoop = AgentHookNormalizer.Normalize(new AgentHookRawPayload { Agent = "claude", Event = "Stop", RawJson = "{\"stop_hook_active\":true}" });
if (claudeStopLoop != null) throw new InvalidOperationException("Claude stop loop guard failed");
var codexDone = AgentHookNormalizer.Normalize(new AgentHookRawPayload { Agent = "codex", Event = "Stop", Cwd = "/tmp/Tally", RawJson = "{\"last_assistant_message\":\"Done with token sk-secret1234567890\"}" });
if (codexDone?.Phase != AgentHookPhase.Completed || codexDone.Detail.Contains("sk-secret"))
    throw new InvalidOperationException("Codex normalize or redaction failed");
var codexInterrupt = AgentHookNormalizer.Normalize(new AgentHookRawPayload { Agent = "codex", Event = "Interrupt", Cwd = "/tmp/Tally" });
if (codexInterrupt?.Phase != AgentHookPhase.Failed || !codexInterrupt.Headline.Contains("任务已中断"))
    throw new InvalidOperationException("Codex Interrupt normalize failed");
var agyAsk = AgentHookNormalizer.Normalize(new AgentHookRawPayload
{
    Agent = "agy",
    Event = "PreToolUse",
    RawJson = "{\"workspacePaths\":[\"/tmp/AgyProj\"],\"toolCall\":{\"name\":\"ask_question\"}}"
});
if (agyAsk?.Agent != AgentKind.Antigravity || agyAsk.Phase != AgentHookPhase.NeedsAttention)
    throw new InvalidOperationException("Antigravity ask_question normalize failed");
var agyCancel = AgentHookNormalizer.Normalize(new AgentHookRawPayload
{
    Agent = "antigravity",
    Event = "Stop",
    Cwd = "/tmp/AgyProj",
    RawJson = "{\"terminationReason\":\"USER_CANCELED\"}"
});
if (agyCancel?.Phase != AgentHookPhase.Idle)
    throw new InvalidOperationException("Antigravity USER_CANCELED normalize failed");

if (AgentHookNormalizer.Normalize(new AgentHookRawPayload
{
    Agent = "workbuddy",
    Event = "Stop",
    Cwd = "/tmp/WB",
    RawJson = "{\"stop_hook_active\":true}"
}) != null)
    throw new InvalidOperationException("WorkBuddy recursive Stop guard failed");

var wbDone = AgentHookNormalizer.Normalize(new AgentHookRawPayload
{
    Agent = "codebuddy",
    Event = "Stop",
    Cwd = "/tmp/WB",
    RawJson = "{\"last_assistant_message\":\"Done cleanly\"}"
});
if (wbDone?.Agent != AgentKind.WorkBuddy || wbDone.Phase != AgentHookPhase.Completed || wbDone.Detail != "Done cleanly")
    throw new InvalidOperationException("WorkBuddy Stop normalize failed");

var wbAuth = AgentHookNormalizer.Normalize(new AgentHookRawPayload
{
    Agent = "workbuddy",
    Event = "Notification",
    Cwd = "/tmp/WB",
    RawJson = "{\"notification_type\":\"auth_success\",\"message\":\"auth_success: dev\"}"
});
if (wbAuth?.Phase != AgentHookPhase.Idle)
    throw new InvalidOperationException("WorkBuddy auth_success Notification should map to Idle");

var dshSubStop = AgentHookNormalizer.Normalize(new AgentHookRawPayload
{
    Agent = "dsh",
    Event = "SubagentStop",
    Cwd = "/tmp/DSH"
});
if (dshSubStop?.Agent != AgentKind.DeepSeekHarness || dshSubStop.Phase != AgentHookPhase.Working)
    throw new InvalidOperationException("DeepSeek Harness SubagentStop normalize failed");

var clineComplete = AgentHookNormalizer.Normalize(new AgentHookRawPayload
{
    Agent = "cline",
    Event = "TaskComplete",
    Cwd = "/tmp/ClineProj"
});
var clineAsk = AgentHookNormalizer.Normalize(new AgentHookRawPayload
{
    Agent = "cline",
    Event = "PreToolUse",
    Cwd = "/tmp/ClineProj",
    RawJson = "{\"preToolUse\":{\"toolName\":\"ask_followup_question\",\"parameters\":{\"question\":\"Proceed deploy?\"}}}"
});
var clineCancel = AgentHookNormalizer.Normalize(new AgentHookRawPayload { Agent = "cline", Event = "TaskCancel", Cwd = "/tmp/ClineProj" });
if (clineComplete?.Phase != AgentHookPhase.Completed || clineAsk?.Phase != AgentHookPhase.NeedsAttention || clineCancel?.Phase != AgentHookPhase.Idle)
    throw new InvalidOperationException("Cline hook normalization failed");

if (AgentHookNormalizer.Normalize(new AgentHookRawPayload { Agent = "qwen-code", Event = "Stop", Cwd = "/tmp/Q" })?.Agent != AgentKind.QwenCode ||
    AgentHookNormalizer.Normalize(new AgentHookRawPayload { Agent = "iflow", Event = "Stop", Cwd = "/tmp/I" })?.Agent != AgentKind.IFlow ||
    AgentHookNormalizer.Normalize(new AgentHookRawPayload { Agent = "auggie", Event = "Stop", Cwd = "/tmp/A" })?.Agent != AgentKind.Augment)
    throw new InvalidOperationException("Qwen/iFlow/Augment agent mapping failed");

var focusedRoute = AlertPresenceRouter.Route(new PresenceSnapshot(false, 2.0, true, false), true, true);
if (!focusedRoute.ShowDesktopBanner || !focusedRoute.UpdateCapsuleAndDock || focusedRoute.PushOnlineMobile || focusedRoute.DispatchExternalWebhook)
    throw new InvalidOperationException("Focused active window should notify locally on desktop");
var pausedRoute = AlertPresenceRouter.Route(new PresenceSnapshot(true, 120.0, false, true, AlertsPaused: true), true, true);
if (pausedRoute.ShowDesktopBanner || pausedRoute.PushOnlineMobile || pausedRoute.DispatchExternalWebhook)
    throw new InvalidOperationException("Paused watch must block all pushes");
var awayRoute = AlertPresenceRouter.Route(new PresenceSnapshot(true, 60.0, false, false), true, true);
if (!awayRoute.ShowDesktopBanner || !awayRoute.PushOnlineMobile || !awayRoute.DispatchExternalWebhook)
    throw new InvalidOperationException("Away route should escalate");

var sandboxHome = Path.Combine(Path.GetTempPath(), "tally-win-hook-test-" + Guid.NewGuid().ToString("N"));
try
{
    var installer = new AgentHookInstaller(sandboxHome, @"C:\Tally\tally-hook.exe", _ => false);
    foreach (var kind in AgentKindExtensions.InstallableCases)
    {
        installer.Install(kind);
        if (installer.DetectStatus(kind) != AgentInstallStatus.Installed)
            throw new InvalidOperationException($"Install failed for {kind}");
        installer.Uninstall(kind);
        if (installer.DetectStatus(kind) == AgentInstallStatus.Installed)
            throw new InvalidOperationException($"Uninstall failed for {kind}");
    }
    var autoConfigured = installer.AutoInstallDetected(["claude"]);
    if (!autoConfigured.Contains(AgentKind.Codex) || autoConfigured.Contains(AgentKind.ClaudeCode))
        throw new InvalidOperationException("AutoInstallDetected failed opt-out or auto upgrade");

    var toml = Path.Combine(installer.ConfigDirectoryPath(AgentKind.Codex), "config.toml");
    var hooksPath = installer.PrimaryConfigPath(AgentKind.Codex);
    const string disabled = "# hooks = true\r\n[features] # global\r\nhooks=false\r\n";
    File.WriteAllText(toml, disabled);
    File.WriteAllText(hooksPath, """
        {"hooks":{"Stop":[{"hooks":[{"type":"command","command":"orca"},{"type":"command","command":"\"C:\\old\\tally-hook.exe\" --agent codex --event Stop"}]},{"hooks":[{"type":"command","command":"echo tally-hook"}]}]}}
        """);
    if (installer.AutoInstallDetected().Contains(AgentKind.Codex) || File.ReadAllText(toml) != disabled)
        throw new InvalidOperationException("Explicit Codex opt-out ignored");
    const string trusted = "[features] # global\r\nhooks=true\r\n[hooks.state.other]\r\nenabled=false\r\n";
    File.WriteAllText(toml, trusted);
    File.WriteAllText(installer.PrimaryConfigPath(AgentKind.ClaudeCode), "{invalid");
    if (!installer.AutoInstallDetected().Contains(AgentKind.Codex) || installer.AutoInstallDetected().Contains(AgentKind.Codex) || File.ReadAllText(toml) != trusted)
        throw new InvalidOperationException("Codex upgrade must preserve prior configuration and tolerate broken sibling configs");
    var stop = System.Text.Json.Nodes.JsonNode.Parse(File.ReadAllText(hooksPath))!["hooks"]!["Stop"]!;
    if (stop[0]!["hooks"]![0]!["command"]!.ToString() != "orca" ||
        stop[0]!["hooks"]![1]!["command"]!.ToString() != "\"C:\\Tally\\tally-hook.exe\" --agent codex --event Stop" ||
        stop[1]!["hooks"]![0]!["command"]!.ToString() != "echo tally-hook")
        throw new InvalidOperationException("Codex hook positions changed during upgrade");
    installer.Uninstall(AgentKind.Codex);
    if (!File.ReadAllText(hooksPath).Contains("orca") || !File.ReadAllText(hooksPath).Contains("echo tally-hook"))
        throw new InvalidOperationException("Uninstall removed sibling commands");
}
finally
{
    if (Directory.Exists(sandboxHome)) Directory.Delete(sandboxHome, recursive: true);
}

var template = BotTemplate.Catalog.Single(t => t.Id == "coding");
var profile = new BotProfile(template.Id,template.Name,template.Purpose,template.Mode,true,false){Apps = ["codex.exe"]};
var mobile = BotProfile.PhoneQuickStart("FlClash.exe")!;
if (!mobile.Share || !mobile.Local || mobile.Audio || mobile.Pictures || mobile.Mic || !mobile.Ready || !mobile.Keywords.Contains("超时") ||
    BotProfile.PhoneQuickStart("zoom.exe")?.Audio != false || BotProfile.PhoneQuickStart("codex.exe")?.TemplateId != "coding" ||
    BotProfile.PhoneQuickStart("chrome.exe", "售罄，缺货")?.Keywords.Length != 2 || BotProfile.PhoneQuickStart("app", ",,") != null)
    throw new InvalidOperationException("Mobile quick start did not stay local and scoped");
var w1 = new BotWindowKey("codex.exe",1,11,100);
var w2 = w1 with {Handle=2};
var shortcut = new BotShortcut("Codex","codex.exe",profile,[w1,w2],[w2],"local");
if (!shortcut.Matches([w2,w1],"local") || shortcut.Matches([w1],"local") ||
    shortcut.Matches([w1,w2 with {ProcessStart=110}],"local") || shortcut.Matches([w1,w2,w1 with {Handle=3}],"local") ||
    (shortcut with {Recipe=profile with {Mic=true}}).Matches([w1,w2],"local") ||
    (shortcut with {Recipe=profile with {Mode="adaptive"}}).Matches([w1,w2],"changed"))
    throw new InvalidOperationException("One-click binding outlived consent");

// Windows CapsulePerimeterTrack & CapsuleWormEngine parity checks (+Y down screen coordinates)
var workArea = new WormRect(0, 0, 1920, 1040);
var archTrack = new CapsulePerimeterTrack(workArea, CapsuleWormTrackMode.ThreeEdgeArch);
var topSample = archTrack.Sample(archTrack.TopCenterDistance());
if (topSample.Edge != CapsulePerimeterEdge.Top || topSample.InwardNormal.Dy <= 0.9)
    throw new InvalidOperationException("Windows top inward normal should point +Y downward");

var loopTrack = new CapsulePerimeterTrack(workArea, CapsuleWormTrackMode.FourEdgeLoop);
if (!loopTrack.IsClosedLoop || loopTrack.TotalLength <= archTrack.TotalLength)
    throw new InvalidOperationException("Windows 4-edge loop length invalid");

var wormEngine = new CapsuleWormEngine(new CapsuleWormConfig { PatrolPace = CapsuleWormPatrolPace.Playful }, seed: 42);
var rightApp = new WormAppTarget("pin-1", "WeChat", new WormRect(workArea.Right - 54, 300, 42, 42));
wormEngine.SyncRestAnchorPoint(new WormPoint(workArea.Right - 14, 420), archTrack);
wormEngine.TriggerPatrolOrEatRound(archTrack, [rightApp], preferEating: true);
var sawBelly = false;
var sawPopOut = false;
for (var stepIdx = 0; stepIdx < 240; stepIdx++)
{
    var wf = wormEngine.Step(1.0 / 30.0, archTrack, [rightApp], new WormStepInput());
    if (wf.AppReactions.TryGetValue("pin-1", out var rx))
    {
        if (rx.Kind == WormAppReactionKind.InsideBelly) sawBelly = true;
        if (rx.Kind == WormAppReactionKind.PoppingOut) sawPopOut = true;
    }
    if (!wf.IsActive && sawPopOut) break;
}
if (!sawBelly || !sawPopOut || wormEngine.Config.LifetimeEatenCount < 1)
    throw new InvalidOperationException("Windows worm eat -> belly -> pop-out lifecycle failed");

wormEngine.StartSnakeGame(loopTrack, [rightApp]);
var gf = wormEngine.Step(0.016, loopTrack, [rightApp], new WormStepInput());
if (!wormEngine.IsSnakeGameActive || gf.MiniGame?.Foods.Count != 2)
    throw new InvalidOperationException("Windows Snake mini-game failed to spawn foods");
wormEngine.StopSnakeGame(loopTrack);
if (wormEngine.IsSnakeGameActive)
    throw new InvalidOperationException("Windows Snake mini-game failed to stop cleanly");

// Markdown normalization, preview stripping & ObservationEvent rendering parity
var rawMd = """
    ### 构建结果

    **页面内容相同，分辨率不同**。
    ```java
    ImageMaker imageMaker = new ImageMaker(reader, 16);
    ```

    | 次数 | 参数 |
    | --- | --- |
    | 1 | 16 |
    """;
var strippedPreview = AgentHookNormalizer.StripMarkdownForPreview(rawMd, 240);
if (strippedPreview.Contains("```", StringComparison.Ordinal) ||
    strippedPreview.Contains("**", StringComparison.Ordinal) ||
    strippedPreview.Contains("| ---", StringComparison.Ordinal) ||
    !strippedPreview.Contains("页面内容相同", StringComparison.Ordinal))
    throw new InvalidOperationException($"Markdown preview strip failed: {strippedPreview}");

var preservedMd = AgentHookNormalizer.SanitizeMarkdown(rawMd, 3200);
if (!preservedMd.Contains("```java\nImageMaker imageMaker", StringComparison.Ordinal) ||
    !preservedMd.Contains("| 次数 | 参数 |", StringComparison.Ordinal))
    throw new InvalidOperationException($"Markdown preservation failed: {preservedMd}");

var truncatedFence = AgentHookNormalizer.SanitizeMarkdown("```java\n" + new string('a', 200), 40);
if (!truncatedFence.EndsWith("\n```", StringComparison.Ordinal))
    throw new InvalidOperationException("Truncated markdown should auto-close open code fences");

var hookEv = AgentHookNormalizer.Normalize(new AgentHookRawPayload
{
    Agent = "codex",
    Event = "agent-turn-complete",
    RawJson = """{"last-assistant-message":"**通过** `count = 1`\n```java\nint x = 1;\n```"}""",
    Cwd = @"C:\repo\one-api",
    Pid = 42
}) ?? throw new InvalidOperationException("Codex normalize returned null");
if (hookEv.Detail.Contains("**", StringComparison.Ordinal) ||
    hookEv.Detail.Contains("```", StringComparison.Ordinal) ||
    !hookEv.MarkdownText.Contains("```java\nint x = 1;\n```", StringComparison.Ordinal))
    throw new InvalidOperationException("AgentHookEvent should keep clean Detail and rich MarkdownText");

var obs = new ObservationEvent(DateTime.Now, "Codex", hookEv.SummaryText)
{
    Title = hookEv.DisplayTitle,
    Markdown = hookEv.MarkdownText,
    Severity = "success"
};
if (!obs.BodyMarkdown.Contains("```java", StringComparison.Ordinal) ||
    obs.PlainSummary.Contains("**", StringComparison.Ordinal))
    throw new InvalidOperationException("ObservationEvent BodyMarkdown / PlainSummary mismatch");

// Persistent channel vs episodic session policy parity
var codingTpl = BotTemplate.Catalog.Single(t => t.Id == "coding");
var meetingTpl = BotTemplate.Catalog.Single(t => t.Id == "meeting");
if (!codingTpl.IsPersistent || meetingTpl.IsPersistent)
    throw new InvalidOperationException("Persistent template policy mismatch");

var dormantCoding = new BotArtifact
{
    Title = codingTpl.Name,
    App = "Codex",
    BundleId = "codex.exe",
    Recipe = new BotProfile(codingTpl.Id, codingTpl.Name, codingTpl.Purpose, "local", true, false) { Apps = ["codex.exe"] },
    Focus = ""
};
if (!dormantCoding.CanReuseForWatch("codex.exe", "Codex", "coding", codingTpl.Purpose, "", codingTpl.Purpose) ||
    dormantCoding.CanReuseForWatch("codex.exe", "Codex", "coding", "只盯报错", "", codingTpl.Purpose) ||
    dormantCoding.CanReuseForWatch("codex.exe", "Codex", "coding", "", "项目A", codingTpl.Purpose))
    throw new InvalidOperationException("Persistent reuse matching failed");

dormantCoding.Archived = true;
if (dormantCoding.CanReuseForWatch("codex.exe", "Codex", "coding", "", "", codingTpl.Purpose))
    throw new InvalidOperationException("Archived persistent record must not be reused");

Console.WriteLine($"Windows: shortcut scopes, {samples.Length} shared Bot scenarios, blue dot filtering, Markdown helpers, persistent session reuse, and CapsuleWorm parity checks passed.");

record Sample(string Template, string Keyword, string Focus, string[] Frames, string[] Alerts);
