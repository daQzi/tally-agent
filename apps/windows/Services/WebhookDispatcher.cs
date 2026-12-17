using System.Net.Http;
using System.Text;
using System.Text.Json;
using DingPin.Windows.Models;

namespace DingPin.Windows.Services;

internal sealed record WebhookHttpRequest(Uri Url, string Body, string ContentType, Dictionary<string, string> Headers);

internal static class WebhookDispatcher
{
    private static readonly HttpClient Client = new() { Timeout = TimeSpan.FromSeconds(8) };

    internal static WebhookHttpRequest? BuildRequest(
        WebhookProviderKind provider,
        string endpointUrl,
        string telegramChatId,
        string pinTitle,
        string headline,
        string excerpt,
        string severity,
        string? remoteUrl,
        bool hideDetails)
    {
        if (provider == WebhookProviderKind.Disabled) return null;
        var cleanUrl = (endpointUrl ?? "").Trim();
        if (!Uri.TryCreate(cleanUrl, UriKind.Absolute, out var uri) || (uri.Scheme != "http" && uri.Scheme != "https"))
            return null;

        var link = string.IsNullOrWhiteSpace(remoteUrl) ? null : remoteUrl.Trim();
        var safeTitle = string.IsNullOrWhiteSpace(pinTitle) ? "Tally" : pinTitle.Trim();
        var safeHeadline = hideDetails ? "有新的关注提醒" : headline;
        var safeExcerpt = hideDetails ? "" : excerpt;
        var summary = $"[{safeTitle}] {safeHeadline}";
        var detail = string.IsNullOrWhiteSpace(safeExcerpt) ? summary : $"{summary}\n{safeExcerpt}";

        if (provider == WebhookProviderKind.Ntfy)
        {
            var body = string.IsNullOrWhiteSpace(safeExcerpt) ? safeHeadline : $"{safeHeadline}\n{safeExcerpt}";
            var headers = new Dictionary<string, string>
            {
                ["Title"] = $"Tally · {safeTitle}",
                ["Tags"] = severity == "warning" || severity == "critical" ? "rotating_light" : (severity == "success" ? "white_check_mark" : "bell")
            };
            if (link != null)
            {
                if (link.StartsWith("http://", StringComparison.OrdinalIgnoreCase) || link.StartsWith("https://", StringComparison.OrdinalIgnoreCase))
                    headers["Click"] = link;
                else
                    body += $"\n📱 远程操控：{link}";
            }
            return new WebhookHttpRequest(uri, body, "text/plain", headers);
        }

        object payload;
        switch (provider)
        {
            case WebhookProviderKind.Feishu:
            {
                var text = $"Tally · {detail}";
                if (link != null) text += $"\n📱 远程操控：{link}";
                payload = new { msg_type = "text", content = new { text } };
                break;
            }
            case WebhookProviderKind.WeCom:
            {
                var content = $"**Tally · {safeTitle}**\n> {safeHeadline}";
                if (!string.IsNullOrWhiteSpace(safeExcerpt)) content += $"\n\n`{safeExcerpt}`";
                if (link != null) content += $"\n\n[📱 打开手机远程操控]({link})";
                payload = new { msgtype = "markdown", markdown = new { content } };
                break;
            }
            case WebhookProviderKind.Bark:
            {
                var dict = new Dictionary<string, object?>
                {
                    ["title"] = $"Tally · {safeTitle}",
                    ["body"] = string.IsNullOrWhiteSpace(safeExcerpt) ? safeHeadline : $"{safeHeadline} — {safeExcerpt}",
                    ["group"] = "Tally"
                };
                if (link != null) dict["url"] = link;
                payload = dict;
                break;
            }
            case WebhookProviderKind.Telegram:
            {
                var chat = (telegramChatId ?? "").Trim();
                if (chat.Length == 0) return null;
                var text = $"Tally · {detail}";
                if (link != null) text += $"\n\n📱 远程操控：{link}";
                payload = new { chat_id = chat, text };
                break;
            }
            default:
            {
                var dict = new Dictionary<string, object?>
                {
                    ["source"] = "Tally",
                    ["pin_title"] = safeTitle,
                    ["severity"] = severity,
                    ["headline"] = safeHeadline,
                    ["ocr_excerpt"] = safeExcerpt,
                    ["timestamp"] = DateTimeOffset.UtcNow.ToString("O")
                };
                if (link != null) dict["remote_url"] = link;
                payload = dict;
                break;
            }
        }

        return new WebhookHttpRequest(uri, JsonSerializer.Serialize(payload), "application/json", []);
    }

    internal static void DispatchBackground(
        AppSettings settings,
        string pinTitle,
        string headline,
        string excerpt,
        string severity,
        string? remoteUrl)
    {
        var req = BuildRequest(
            settings.WebhookProvider,
            settings.WebhookUrl,
            settings.WebhookTelegramChatId,
            pinTitle,
            headline,
            excerpt,
            severity,
            remoteUrl,
            settings.HideNotificationDetails);
        if (req == null) return;
        _ = Task.Run(async () =>
        {
            try { await SendAsync(req).ConfigureAwait(false); } catch { }
        });
    }

    internal static async Task<string> SendAsync(WebhookHttpRequest req, CancellationToken ct = default)
    {
        using var message = new HttpRequestMessage(HttpMethod.Post, req.Url)
        {
            Content = new StringContent(req.Body, Encoding.UTF8, req.ContentType)
        };
        foreach (var kv in req.Headers)
        {
            message.Headers.TryAddWithoutValidation(kv.Key, kv.Value);
        }
        using var resp = await Client.SendAsync(message, ct).ConfigureAwait(false);
        resp.EnsureSuccessStatusCode();
        return $"HTTP {(int)resp.StatusCode} OK";
    }
}
