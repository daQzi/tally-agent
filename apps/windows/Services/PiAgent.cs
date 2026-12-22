using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.Json;
using DingPin.Windows.Models;

namespace DingPin.Windows.Services;

internal sealed record PiModel(string Provider, string BaseUrl, string Name)
{
    internal static PiModel From(AiProviderConfig settings, string? model = null) =>
        new(settings.ChannelName switch { "Anthropic" => "anthropic", "Ollama" => "ollama", _ => "openai" },
            settings.BaseUrl.Trim(), string.IsNullOrWhiteSpace(model) ? settings.ModelName.Trim() : model.Trim());

    internal static PiModel FromCloudManaged(string managedBaseUrl, string? model = null) =>
        new("openai", managedBaseUrl.Trim(), string.IsNullOrWhiteSpace(model) ? "tally-fast" : model.Trim());
}

internal sealed class PiDaemonWorker : IDisposable
{
    internal readonly string DirectoryPath;
    private readonly Process _process;
    private readonly StreamWriter _input;
    private readonly StreamReader _output;
    private bool _disposed;

    internal bool IsAlive => !_disposed && !_process.HasExited;

    internal PiDaemonWorker(string directory, string runtime, string script)
    {
        DirectoryPath = directory;
        var start = new ProcessStartInfo(runtime)
        {
            WorkingDirectory = directory, UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
            StandardInputEncoding = new UTF8Encoding(false), StandardOutputEncoding = new UTF8Encoding(false)
        };
        start.ArgumentList.Add(script);
        start.ArgumentList.Add("--daemon");
        start.Environment.Clear();
        if (OperatingSystem.IsWindows()) start.Environment["SystemRoot"] = Environment.GetEnvironmentVariable("SystemRoot");
        _process = Process.Start(start) ?? throw new InvalidOperationException("Pi 未能启动");
        _ = _process.StandardError.BaseStream.CopyToAsync(Stream.Null);
        _input = _process.StandardInput;
        _output = _process.StandardOutput;
    }

    internal async Task WriteLineAsync(object value, CancellationToken ct)
    {
        await _input.WriteLineAsync(JsonSerializer.Serialize(value).AsMemory(), ct).ConfigureAwait(false);
        await _input.FlushAsync(ct).ConfigureAwait(false);
    }

    internal Task<string?> ReadLineAsync(CancellationToken ct) => _output.ReadLineAsync(ct).AsTask();

    internal void Kill()
    {
        if (_disposed) return;
        _disposed = true;
        try { if (!_process.HasExited) _process.Kill(entireProcessTree: true); }
        catch (InvalidOperationException) { }
        _process.Dispose();
    }

    public void Dispose() => Kill();
}

internal static class PiWorkerPool
{
    private static readonly object PoolLock = new();
    private static readonly Stack<PiDaemonWorker> Idle = new();
    private const int MaxIdle = 2;

    internal static (PiDaemonWorker Worker, bool Reused) Acquire(string directory, string runtime, string script)
    {
        lock (PoolLock)
        {
            while (Idle.Count > 0)
            {
                var w = Idle.Pop();
                if (w.IsAlive && string.Equals(w.DirectoryPath, directory, StringComparison.OrdinalIgnoreCase))
                    return (w, true);
                w.Kill();
            }
        }
        return (new PiDaemonWorker(directory, runtime, script), false);
    }

    internal static void Release(PiDaemonWorker worker, bool healthy)
    {
        lock (PoolLock)
        {
            if (healthy && worker.IsAlive && Idle.Count < MaxIdle)
            {
                Idle.Push(worker);
                return;
            }
        }
        worker.Kill();
    }

    internal static void ShutdownAll()
    {
        List<PiDaemonWorker> stale;
        lock (PoolLock)
        {
            if (Idle.Count == 0) return;
            stale = new List<PiDaemonWorker>(Idle);
            Idle.Clear();
        }
        foreach (var worker in stale) worker.Kill();
    }
}

// The host owns model credentials and all data access. Each turn gets only the selected run's snapshot.
internal sealed class PiAgent(PiModel model, string key)
{
    internal sealed record Message(string Role, string Text);
    private static readonly object TimelineTool = new
    {
        name = "search_timeline", description = "按关键词查找本轮记录。只返回已有的原话、画面文字和时间。",
        parameters = new { type = "object", properties = new { query = new { type = "string", minLength = 1, maxLength = 120 } },
            required = new[] { "query" }, additionalProperties = false }
    };

    internal async Task<string> ReplyAsync(string system, string prompt, int maxTokens, CancellationToken token,
        string? image = null, Message[]? history = null, string[]? timeline = null, Action<string>? progress = null)
    {
        if (model.Name.Length == 0 || !Uri.TryCreate(model.BaseUrl, UriKind.Absolute, out var endpoint) ||
            endpoint.Scheme is not ("http" or "https") || model.Provider != "ollama" && string.IsNullOrWhiteSpace(key))
            throw new InvalidOperationException("请先在设置 → AI 模型中配置服务地址、模型和密钥。");
        var directory = Path.Combine(AppContext.BaseDirectory, "Pi");
        var runtime = Path.Combine(directory, "node.exe");
        var script = Path.Combine(directory, "agent.mjs");
        if (!File.Exists(runtime) || !File.Exists(script)) throw new InvalidOperationException("未找到 Pi 运行组件，请重新安装 Tally。");

        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(token);
        timeout.CancelAfter(TimeSpan.FromSeconds(120));
        var ct = timeout.Token;
        ct.ThrowIfCancellationRequested();

        var reqId = Guid.NewGuid().ToString("N");
        var requestEnvelope = new
        {
            reqId,
            type = "request",
            payload = new
            {
                provider = model.Provider, model = model.Name, baseURL = model.BaseUrl,
                apiKey = model.Provider == "ollama" ? "" : key,
                system, prompt, maxTokens,
                history = history?.Select(m => new { role = m.Role, text = m.Text }),
                images = image is { Length: > 0 } ? new[] { image } : [],
                tools = timeline is { Length: > 0 } ? new[] { TimelineTool } : []
            }
        };

        for (var attempt = 0; attempt < 2; attempt++)
        {
            var (worker, reused) = attempt == 0
                ? PiWorkerPool.Acquire(directory, runtime, script)
                : (new PiDaemonWorker(directory, runtime, script), false);
            var workerHealthy = false;
            var receivedEvent = false;
            using var cancelKill = ct.Register(() => worker.Kill());
            try
            {
                try
                {
                    await worker.WriteLineAsync(requestEnvelope, ct).ConfigureAwait(false);
                }
                catch (Exception) when (reused && attempt == 0 && !ct.IsCancellationRequested)
                {
                    worker.Kill();
                    continue;
                }

                var result = new StringBuilder();
                var lastUpdate = 0L;
                while (await worker.ReadLineAsync(ct).ConfigureAwait(false) is { } line)
                {
                    if (string.IsNullOrWhiteSpace(line)) continue;
                    receivedEvent = true;
                    using var doc = JsonDocument.Parse(line);
                    var evt = doc.RootElement;
                    if (evt.TryGetProperty("reqId", out var evtReqId) && evtReqId.GetString() != reqId)
                        throw new InvalidDataException("Pi 会话响应失配。");
                    switch (evt.GetProperty("type").GetString())
                    {
                        case "delta":
                            result.Append(evt.GetProperty("text").GetString());
                            if (progress != null && Environment.TickCount64 - lastUpdate >= 100)
                            {
                                progress(result.ToString());
                                lastUpdate = Environment.TickCount64;
                            }
                            break;
                        case "tool" when timeline != null && evt.GetProperty("name").GetString() == "search_timeline":
                            var query = evt.GetProperty("args").GetProperty("query").GetString()?.Trim();
                            if (query is not { Length: > 0 and <= 120 }) throw new InvalidDataException("无效的时间线查询");
                            var text = string.Join("\n",timeline.Where(t => t.Contains(query,StringComparison.OrdinalIgnoreCase)).TakeLast(10));
                            await worker.WriteLineAsync(new
                            {
                                reqId,
                                type = "response",
                                payload = new { id = evt.GetProperty("id").GetString(), text = text.Length == 0 ? "本轮没有匹配记录。" : text, error = false }
                            }, ct).ConfigureAwait(false);
                            break;
                        case "done":
                            workerHealthy = true;
                            return result.ToString().Trim();
                        case "error":
                            workerHealthy = true;
                            throw new InvalidOperationException(evt.GetProperty("text").GetString());
                        default:
                            throw new InvalidDataException("Pi 返回了不支持的事件。");
                    }
                }
                if (reused && attempt == 0 && !receivedEvent && !ct.IsCancellationRequested)
                {
                    worker.Kill();
                    continue;
                }
                throw new InvalidOperationException("Pi 连接已中断。");
            }
            finally
            {
                PiWorkerPool.Release(worker, workerHealthy && !ct.IsCancellationRequested);
            }
        }
        throw new InvalidOperationException("Pi 连接已中断。");
    }
}
