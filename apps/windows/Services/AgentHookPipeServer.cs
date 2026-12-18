using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Text;
using System.Text.Json;
using DingPin.Windows.Models;

namespace DingPin.Windows.Services;

internal sealed class AgentHookPipeServer : IDisposable
{
    private readonly Action<AgentHookRawPayload> _onPayload;
    private readonly CancellationTokenSource _cts = new();
    private readonly string _pipeName;
    private readonly Task _loop;
    private bool _disposed;

    internal string SyncedBinaryPath { get; private set; }

    internal AgentHookPipeServer(Action<AgentHookRawPayload> onPayload)
    {
        _onPayload = onPayload;
        _pipeName = $"DingPin.AgentHook.{Process.GetCurrentProcess().SessionId}";
        SyncedBinaryPath = SyncHookBinary();
        _loop = Task.Run(() => ListenLoopAsync(_cts.Token));
    }

    private static string SyncHookBinary()
    {
        var dst = AgentHookInstaller.DefaultHookBinaryPath();
        var src = Path.Combine(AppContext.BaseDirectory, "tally-hook.exe");
        if (!File.Exists(src)) return dst;
        try
        {
            var dir = Path.GetDirectoryName(dst);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            var copy = !File.Exists(dst)
                || new FileInfo(src).Length != new FileInfo(dst).Length
                || File.GetLastWriteTimeUtc(src) > File.GetLastWriteTimeUtc(dst);
            if (copy) File.Copy(src, dst, overwrite: true);
            return dst;
        }
        catch
        {
            // A temporary install path changes Codex's hook identity. Retry on next start.
            return dst;
        }
    }

    private async Task ListenLoopAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            try
            {
                await using var server = new NamedPipeServerStream(
                    _pipeName,
                    PipeDirection.In,
                    NamedPipeServerStream.MaxAllowedServerInstances,
                    PipeTransmissionMode.Byte,
                    PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
                await server.WaitForConnectionAsync(ct).ConfigureAwait(false);
                using var reader = new StreamReader(server, Encoding.UTF8, detectEncodingFromByteOrderMarks: false, bufferSize: 4096, leaveOpen: true);
                while (!ct.IsCancellationRequested)
                {
                    var line = await reader.ReadLineAsync(ct).ConfigureAwait(false);
                    if (line == null) break;
                    if (string.IsNullOrWhiteSpace(line)) continue;
                    var payload = JsonSerializer.Deserialize<AgentHookRawPayload>(line);
                    if (payload != null) _onPayload(payload);
                }
            }
            catch (OperationCanceledException)
            {
                break;
            }
            catch
            {
                await Task.Delay(150, ct).ConfigureAwait(false);
            }
        }
    }

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;
        _cts.Cancel();
        try { _loop.Wait(TimeSpan.FromMilliseconds(300)); } catch { }
        _cts.Dispose();
    }
}
