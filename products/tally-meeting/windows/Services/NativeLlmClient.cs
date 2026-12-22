using System;
using System.Collections.Generic;
using System.Net.Http;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using DingPin.Windows.Models;
using DingPin.Windows.Services;

namespace DingPin.Windows.Meeting.Services;

/// <summary>
/// Lightweight native .NET <see cref="HttpClient"/> LLM client supporting OpenAI-compatible,
/// Anthropic, local Ollama, and Tally Cloud Managed AI endpoints (using strict pinned CA TLS).
/// Completely replaces the 118 MB Node.js Pi runtime on Windows.
/// </summary>
public sealed class NativeLlmClient
{
    public sealed record ModelSpec(string Provider, string BaseUrl, string Name)
    {
        public static ModelSpec From(AiProviderConfig cfg) => new(
            cfg.ChannelName switch
            {
                "Anthropic" => "anthropic",
                "Ollama" => "ollama",
                _ => "openai"
            },
            (cfg.BaseUrl ?? string.Empty).Trim().TrimEnd('/'),
            (cfg.ModelName ?? string.Empty).Trim());

        public static ModelSpec FromCloudManaged(string managedBaseUrl) =>
            new("openai", managedBaseUrl.Trim().TrimEnd('/'), "tally-fast");
    }

    private readonly ModelSpec _model;
    private readonly string _apiKey;

    public NativeLlmClient(ModelSpec model, string apiKey)
    {
        _model = model;
        _apiKey = (apiKey ?? string.Empty).Trim();
    }

    public async Task<string> ReplyAsync(string systemPrompt, string userPrompt, int maxTokens, CancellationToken ct)
    {
        if (string.IsNullOrWhiteSpace(_model.Name) ||
            !Uri.TryCreate(_model.BaseUrl, UriKind.Absolute, out var baseUri) ||
            baseUri.Scheme is not ("http" or "https") ||
            (_model.Provider != "ollama" && string.IsNullOrWhiteSpace(_apiKey)))
        {
            throw new InvalidOperationException("请先在「AI 模型」配置服务地址、模型与 API Key，或登录 Tally Cloud 账号启用托管 AI。");
        }

        string url;
        string bodyJson;
        var headers = new Dictionary<string, string>();

        if (_model.Provider == "anthropic")
        {
            url = _model.BaseUrl.EndsWith("/v1", StringComparison.OrdinalIgnoreCase)
                ? $"{_model.BaseUrl}/messages"
                : $"{_model.BaseUrl}/v1/messages";
            headers["x-api-key"] = _apiKey;
            headers["anthropic-version"] = "2023-06-01";
            bodyJson = JsonSerializer.Serialize(new
            {
                model = _model.Name,
                max_tokens = Math.Clamp(maxTokens, 64, 4096),
                system = systemPrompt,
                messages = new[] { new { role = "user", content = userPrompt } }
            });
        }
        else if (_model.Provider == "ollama")
        {
            url = $"{_model.BaseUrl}/api/chat";
            bodyJson = JsonSerializer.Serialize(new
            {
                model = _model.Name,
                stream = false,
                messages = new[]
                {
                    new { role = "system", content = systemPrompt },
                    new { role = "user", content = userPrompt }
                }
            });
        }
        else
        {
            url = _model.BaseUrl.EndsWith("/chat/completions", StringComparison.OrdinalIgnoreCase)
                ? _model.BaseUrl
                : $"{_model.BaseUrl}/chat/completions";
            if (!string.IsNullOrWhiteSpace(_apiKey))
                headers["Authorization"] = $"Bearer {_apiKey}";
            bodyJson = JsonSerializer.Serialize(new
            {
                model = _model.Name,
                max_tokens = Math.Clamp(maxTokens, 64, 4096),
                temperature = 0.2,
                messages = new[]
                {
                    new { role = "system", content = systemPrompt },
                    new { role = "user", content = userPrompt }
                }
            });
        }

        var (status, raw, netErr) = await PinnedCaCloudTransport
            .SendAsync("POST", url, headers, bodyJson, 90_000, ct)
            .ConfigureAwait(false);

        if (status == 0)
            throw new InvalidOperationException($"模型服务连接失败：{netErr}");
        if (status is < 200 or >= 300)
            throw new InvalidOperationException($"模型接口返回错误 (HTTP {status})");

        using var doc = JsonDocument.Parse(raw);
        var root = doc.RootElement;

        if (_model.Provider == "anthropic" &&
            root.TryGetProperty("content", out var contentArr) &&
            contentArr.ValueKind == JsonValueKind.Array)
        {
            var sb = new StringBuilder();
            foreach (var item in contentArr.EnumerateArray())
            {
                if (item.TryGetProperty("text", out var t) && t.ValueKind == JsonValueKind.String)
                    sb.Append(t.GetString());
            }
            return sb.ToString().Trim();
        }

        if (_model.Provider == "ollama" &&
            root.TryGetProperty("message", out var msg) &&
            msg.TryGetProperty("content", out var ollamaText))
        {
            return (ollamaText.GetString() ?? string.Empty).Trim();
        }

        if (root.TryGetProperty("choices", out var choices) &&
            choices.ValueKind == JsonValueKind.Array &&
            choices.GetArrayLength() > 0 &&
            choices[0].TryGetProperty("message", out var choiceMsg) &&
            choiceMsg.TryGetProperty("content", out var content))
        {
            return (content.GetString() ?? string.Empty).Trim();
        }

        throw new InvalidOperationException("模型返回格式无法解析。");
    }
}
