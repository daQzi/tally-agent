using System;
using System.IO;
using System.IO.Pipes;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using DingPin.Windows.Bridge;

namespace DingPin.Windows.Services.Service;

/// <summary>
/// Headless background host worker hosted by <see cref="DingPinWindowsService"/> in Session 0 (`SYSTEM`).
/// Serves named-pipe management requests on <c>\\.\pipe\Tally.HostService.v1</c> and keeps QUIC host online.
/// </summary>
public sealed class ServiceHostWorker : IDisposable
{
    private readonly CancellationTokenSource _cts = new();
    private SettingsStore? _settings;
    private DpapiSecretStore? _secrets;
    private WatchEngine? _watchEngine;
    private ListenEngine? _listenEngine;
    private RemoteHostController? _remoteHost;
    private Task? _pipeLoopTask;
    private bool _requiredUpdate;

    public void Start()
    {
        ServicePathsAndConfig.IsRunningAsServiceProcess = true;
        _settings = new SettingsStore();
        _secrets = new DpapiSecretStore();
        _watchEngine = new WatchEngine(_settings, _secrets);
        _listenEngine = new ListenEngine(_settings, _secrets);
        _watchEngine.BindListen(_listenEngine);
        _watchEngine.PinClosed += _listenEngine.ForgetClosedPin;
        _remoteHost = new RemoteHostController(_settings, _watchEngine, _listenEngine);
        _pipeLoopTask = Task.Run(() => CheckForUpdateAndRunAsync(_cts.Token), _cts.Token);
    }

    private async Task CheckForUpdateAndRunAsync(CancellationToken ct)
    {
        var result = await UpdateService.CheckForUpdatesAsync(_settings?.Current.UpdateChannel).ConfigureAwait(false);
        if (ct.IsCancellationRequested) return;
        if (result.IsSuccess)
        {
            UpdateService.SaveRequiredUpdate(result.Release?.MinimumVersion is not null ? result.Release : null);
        }
        RefreshUpdateGate();
        await RunPipeServerLoopAsync(ct).ConfigureAwait(false);
    }

    private void RefreshUpdateGate()
    {
        _requiredUpdate = UpdateService.LoadRequiredUpdate() is not null;
        if (_requiredUpdate) _remoteHost?.StopHost();
        else _remoteHost?.StartHost();
    }

    private async Task RunPipeServerLoopAsync(CancellationToken ct)
    {
        var security = BuildPipeSecurity();
        while (!ct.IsCancellationRequested)
        {
            try
            {
                using var server = NamedPipeServerStreamAcl.Create(
                    ServicePathsAndConfig.PipeName,
                    PipeDirection.InOut,
                    4,
                    PipeTransmissionMode.Message,
                    PipeOptions.Asynchronous,
                    0,
                    0,
                    security);

                await server.WaitForConnectionAsync(ct).ConfigureAwait(false);
                using var reader = new StreamReader(server, Encoding.UTF8, detectEncodingFromByteOrderMarks: false, leaveOpen: true);
                var reqLine = await reader.ReadLineAsync(ct).ConfigureAwait(false);
                var respJson = HandlePipeCommand(reqLine ?? "{}");
                var respBytes = Encoding.UTF8.GetBytes(respJson + "\n");
                await server.WriteAsync(respBytes, ct).ConfigureAwait(false);
                await server.FlushAsync(ct).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                break;
            }
            catch
            {
                try { await Task.Delay(350, ct).ConfigureAwait(false); } catch { break; }
            }
        }
    }

    private string HandlePipeCommand(string rawJson)
    {
        var cmd = "status";
        try
        {
            using var doc = JsonDocument.Parse(rawJson);
            if (doc.RootElement.TryGetProperty("cmd", out var el))
            {
                cmd = el.GetString() ?? "status";
            }
        }
        catch
        {
        }

        if (cmd == "update_gate_changed")
        {
            RefreshUpdateGate();
        }
        else if (_requiredUpdate && cmd is not ("status" or "diagnostic_log"))
        {
            return JsonSerializer.Serialize(new { ok = false, requiresUpdate = true });
        }

        switch (cmd)
        {
            case "diagnostic_log":
                return JsonSerializer.Serialize(_remoteHost?.ConnectionLogSnapshot() ?? Array.Empty<string>());

            case "send_sas":
                var sasRc = WinMediaBridge.dp_win_send_sas();
                return JsonSerializer.Serialize(new { ok = sasRc == 0, rc = sasRc });

            case "rotate_pin":
                _settings?.ReloadConnectionModes();
                _remoteHost?.RotatePin();
                _settings?.Flush();
                break;

            case "connection_modes_changed":
                _settings?.ReloadConnectionModes();
                _remoteHost?.StopHost();
                _remoteHost?.StartHost();
                break;

            case "start_host":
                _settings?.ReloadConnectionModes();
                _remoteHost?.ResumeAccess();
                break;

            case "stop_host":
                _remoteHost?.PauseAccess();
                break;
        }

        return JsonSerializer.Serialize(new
        {
            ok = true,
            requiresUpdate = _requiredUpdate,
            allowDingPinNetwork = _settings?.Current.AllowDingPinNetwork ?? false,
            allowTailscale = _settings?.Current.AllowTailscale ?? false,
            isRunning = _remoteHost?.IsRunning ?? false,
            isClientConnected = _remoteHost?.IsClientConnected ?? false,
            access = _remoteHost?.AccessState,
            fingerprint = _remoteHost?.PairingFingerprint ?? string.Empty,
            deviceId = _remoteHost?.DeviceId ?? string.Empty,
            deviceCode = _remoteHost?.DeviceCode ?? string.Empty,
            formattedCode = _remoteHost?.FormattedCode ?? "—",
            boundPort = _remoteHost?.BoundPort ?? 0,
            lanIp = _remoteHost?.LanIp ?? string.Empty,
            status = _remoteHost?.StatusText ?? string.Empty
        });
    }

    private static PipeSecurity BuildPipeSecurity()
    {
        var security = new PipeSecurity();
        security.AddAccessRule(new PipeAccessRule(
            new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null),
            PipeAccessRights.FullControl,
            AccessControlType.Allow));
        security.AddAccessRule(new PipeAccessRule(
            new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null),
            PipeAccessRights.FullControl,
            AccessControlType.Allow));
        security.AddAccessRule(new PipeAccessRule(
            new SecurityIdentifier(WellKnownSidType.AuthenticatedUserSid, null),
            PipeAccessRights.ReadWrite,
            AccessControlType.Allow));
        return security;
    }

    public void Stop()
    {
        _cts.Cancel();
        try { _pipeLoopTask?.Wait(1500); } catch { }
        _remoteHost?.Dispose();
        _listenEngine?.Dispose();
        _watchEngine?.Dispose();
    }

    public void Dispose()
    {
        Stop();
        _cts.Dispose();
    }
}
