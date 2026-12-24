using System.Diagnostics;
using DingPin.Windows.Services.Viewport;

namespace DingPin.Windows.Services;

public sealed partial class RemoteHostController
{
    private LayoutSequence _layout = new();
    private Task _layoutWorker = Task.CompletedTask;
    private long _layoutState, _captureSample;
    private string _layoutResult = "applied", _layoutReason = "";
    private CancellationTokenSource? _placementWatch;

    // Appended under _targetGate. Never hold the capture lock across Win32 calls or frame waits.
    private void QueueLayoutLocked(Func<Task> work)
    {
        _layoutWorker = _layoutWorker.ContinueWith(async _ =>
        {
            try { await work().ConfigureAwait(false); }
            catch (Exception e) { Trace.TraceError("Window layout failed: {0}", e.Message); }
        }, CancellationToken.None, TaskContinuationOptions.None, TaskScheduler.Default).Unwrap();
    }

    private void RetireLayoutLocked()
    {
        _placementWatch?.Cancel();
        _layout.Retire();
        QueueLayoutLocked(() =>
        {
            var restored = _mobileViewport.Restore();
            _layoutResult = restored ? "applied" : "failed";
            _layoutReason = restored ? "" : "restore_pending";
            return Task.CompletedTask;
        });
    }

    private void EnqueueLayout(string json)
    {
        if (LayoutRequest.Parse(json) is not { } request) return;
        lock (_targetGate)
        {
            var seq = _layout;
            var epoch = seq.Epoch;
            QueueLayoutLocked(async () =>
            {
                bool Active() => seq == _layout && epoch == seq.Epoch && IsClientConnected;
                bool Allowed() => _settings.Current.AllowRemoteControl && !_paused && _acceptingClients;
                bool Current()
                {
                    lock (_targetGate) return Active() && Allowed() && seq.Latest == request &&
                        TryResolveActiveTargetHwnd(request.WindowId, out var hwnd) && hwnd != 0;
                }
                void Report(string phase, string? rejection = null)
                {
                    var adjustable = rejection == null && MobileViewportCoordinator.CanMaximize(request.WindowId);
                    lock (_targetGate)
                    {
                        if (!Active()) return;
                        var result = rejection == null ? _layoutResult : rejection == "superseded" ? "superseded" : "rejected";
                        SendExt("window_layout_state", new
                        {
                            protocolVersion = 1, requestId = request.RequestId, windowId = request.WindowId,
                            layoutSessionId = seq.Session, targetEpoch = epoch, bundleId = _activeTargetBundleId ?? "",
                            clientRevision = seq.Latest?.ClientRevision ?? 0, stateRevision = ++_layoutState,
                            phase = result is "failed" or "rejected" or "superseded" ? "failed" : phase, result,
                            effectiveMode = _mobileViewport.RestorePending ? "unknown" : "original",
                            allowControl = Allowed(), adjustable,
                            blockedReason = !Allowed() ? "permission_denied" : !adjustable ? "window_not_resizable" : "",
                            maximizeActive = _mobileViewport.Maximized, restorePending = _mobileViewport.RestorePending,
                            ownsPlacement = _mobileViewport.OwnsPlacement, reason = rejection ?? _layoutReason
                        });
                    }
                }
                string decision;
                lock (_targetGate)
                {
                    if (!Active()) return;
                    var valid = TryResolveActiveTargetHwnd(request.WindowId, out var hwnd) && hwnd != 0 &&
                        _activeTargetWindowId != FullDesktopWindowId && !string.IsNullOrWhiteSpace(_activeTargetBundleId);
                    decision = seq.Accept(request, valid ? _activeTargetWindowId : 0, Allowed());
                    if (decision == "apply") _placementWatch?.Cancel();
                }
                if (decision == "replay") { Report("stable"); return; }
                if (decision != "apply") { Report("failed", decision); return; }
                if (_mobileViewport.RestorePending && request.Action != "restore")
                {
                    _layoutResult = "failed";
                    _layoutReason = "restore_pending";
                    Report("failed");
                    return;
                }
                var maximize = request.Action == "set" && request.Maximize == true;
                _layoutResult = "pending";
                _layoutReason = "";
                Report(maximize ? "applying" : "restoring");
                if (!Current()) return;
                var outcome = maximize ? _mobileViewport.Maximize(request.WindowId, Current) :
                    _mobileViewport.Restore(request.Action == "restore") ? "applied" : "restore_pending";
                if (outcome == "applied")
                {
                    var sample = Interlocked.Read(ref _captureSample);
                    Interlocked.Exchange(ref _forceNextKeyframe, 1);
                    // Wait for two post-placement samples; the first may have been in flight.
                    for (var i = 0; Current() && i < 100 && Interlocked.Read(ref _captureSample) - sample < 2; i++)
                        await Task.Delay(30).ConfigureAwait(false);
                    if (Interlocked.Read(ref _captureSample) - sample < 2) outcome = "capture_pending";
                }
                if (!Current()) { _mobileViewport.Restore(); return; }
                if (outcome != "applied" && outcome != "restore_pending" && !_mobileViewport.Restore()) outcome = "restore_pending";
                _layoutResult = outcome == "applied" ? outcome : "failed";
                _layoutReason = outcome == "applied" ? "" : outcome;
                Report("stable");
                if (!maximize || outcome != "applied") return;
                lock (_targetGate)
                {
                    if (!Active()) return;
                    var token = (_placementWatch = new CancellationTokenSource()).Token;
                    _ = Task.Run(async () =>
                    {
                        while (!token.IsCancellationRequested)
                        {
                            await Task.Delay(750, token).ConfigureAwait(false);
                            lock (_targetGate)
                            {
                                if (!Current()) return;
                                QueueLayoutLocked(() =>
                                {
                                    if (!token.IsCancellationRequested && Current() && _mobileViewport.Overridden(request.WindowId))
                                    {
                                        lock (_targetGate) { if (Active()) _placementWatch?.Cancel(); }
                                        Report("user_overridden");
                                    }
                                    return Task.CompletedTask;
                                });
                            }
                        }
                    }, token);
                }
            });
        }
    }
}
