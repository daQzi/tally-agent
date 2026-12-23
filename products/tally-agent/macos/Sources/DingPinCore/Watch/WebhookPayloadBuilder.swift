import Foundation

public struct WebhookHTTPRequest: Sendable, Equatable {
    public let url: URL
    public let method: String
    public let headers: [String: String]
    public let body: Data
}

/// Pure JSON/HTTP payload builder for zero-server local Webhook dispatches
/// (Feishu, WeCom, Bark, Telegram, ntfy, Generic JSON).
public enum WebhookPayloadBuilder {
    public static func buildRequest(
        config: WebhookConfig,
        alert: WatchAlertEvent,
        remoteURL: String? = nil,
        hideDetails: Bool = false
    ) -> WebhookHTTPRequest? {
        guard config.provider != .disabled else { return nil }
        let trimmedURL = config.endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty, let url = URL(string: trimmedURL), url.scheme?.hasPrefix("http") == true else {
            return nil
        }

        let cleanedLink = remoteURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeLink = (cleanedLink?.isEmpty == false) ? cleanedLink : nil

        let safePinTitle = alert.pinTitle
        let safeHeadline = hideDetails ? "有新的关注提醒" : alert.headline
        let safeExcerpt = hideDetails ? "" : alert.ocrExcerpt
        let rawFullBody = hideDetails ? "" : (alert.markdownBody?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        let safeFullBody = hideDetails ? "" : (rawFullBody.isEmpty ? safeExcerpt : rawFullBody)
        let plainFullBody = hideDetails ? "" : AgentHookNormalizer.formatMarkdownForNotification(safeFullBody, maxLength: 4000)
        let summary = "[\(safePinTitle)] \(safeHeadline)"
        let hasDistinctFullPlain = !plainFullBody.isEmpty && plainFullBody != safeHeadline
        let hasDistinctFullMarkdown = !safeFullBody.isEmpty && safeFullBody != safeHeadline
        let detail = hasDistinctFullPlain
            ? "\(summary)\n\n\(utf8Prefix(plainFullBody, maxBytes: 3600))"
            : summary

        if config.provider == .ntfy {
            var body = hasDistinctFullPlain
                ? "\(safeHeadline)\n\n\(utf8Prefix(plainFullBody, maxBytes: 3400))"
                : safeHeadline
            var headers: [String: String] = [
                "Content-Type": "text/plain; charset=utf-8",
                "Title": "Tally · \(safePinTitle)"
            ]
            switch alert.severity {
            case .critical, .warning:
                headers["Priority"] = "high"
                headers["Tags"] = "rotating_light"
            case .success:
                headers["Tags"] = "white_check_mark"
            case .info:
                headers["Tags"] = "bell"
            }
            if let activeLink {
                if activeLink.hasPrefix("http://") || activeLink.hasPrefix("https://") {
                    headers["Click"] = activeLink
                } else {
                    body += "\n📱 远程操控：\(activeLink)"
                }
            }
            guard let data = body.data(using: .utf8) else { return nil }
            return WebhookHTTPRequest(url: url, method: "POST", headers: headers, body: data)
        }

        let payloadObject: [String: Any]

        switch config.provider {
        case .disabled, .ntfy:
            return nil

        case .feishu:
            var text = "Tally · \(detail)"
            if let activeLink {
                text += "\n📱 远程操控：\(activeLink)"
            }
            payloadObject = [
                "msg_type": "text",
                "content": ["text": text]
            ]

        case .wecom:
            var content = "**Tally · \(safePinTitle)**\n> \(safeHeadline)"
            if hasDistinctFullMarkdown {
                content += "\n\n\(utf8Prefix(safeFullBody, maxBytes: 3400))"
            }
            if let activeLink {
                content += "\n\n[📱 打开手机远程操控](\(activeLink))"
            }
            payloadObject = [
                "msgtype": "markdown",
                "markdown": [
                    "content": content
                ]
            ]

        case .bark:
            var dict: [String: Any] = [
                "title": "Tally · \(safePinTitle)",
                "subtitle": safeHeadline,
                "body": plainFullBody.isEmpty ? safeHeadline : utf8Prefix(plainFullBody, maxBytes: 1500),
                "group": "Tally"
            ]
            if let activeLink {
                dict["url"] = activeLink
            }
            payloadObject = dict

        case .telegram:
            let chatID = config.telegramChatID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !chatID.isEmpty else { return nil }
            var text = "Tally · \(detail)"
            if let activeLink {
                text += "\n\n📱 远程操控：\(activeLink)"
            }
            payloadObject = [
                "chat_id": chatID,
                "text": text
            ]

        case .genericJSON:
            let iso = ISO8601DateFormatter().string(from: alert.triggeredAt)
            var dict: [String: Any] = [
                "source": "Tally",
                "pin_id": alert.pinID.uuidString,
                "pin_title": safePinTitle,
                "rule": alert.ruleKind.rawValue,
                "severity": alert.severity.rawValue,
                "headline": safeHeadline,
                "ocr_excerpt": safeExcerpt,
                "markdown_body": safeFullBody,
                "timestamp": iso
            ]
            if let activeLink {
                dict["remote_url"] = activeLink
            }
            payloadObject = dict
        }

        guard let data = try? JSONSerialization.data(
            withJSONObject: payloadObject,
            options: [.sortedKeys, .withoutEscapingSlashes]
        ) else {
            return nil
        }

        return WebhookHTTPRequest(
            url: url,
            method: "POST",
            headers: ["Content-Type": "application/json; charset=utf-8"],
            body: data
        )
    }

    static func utf8Prefix(_ text: String, maxBytes: Int) -> String {
        guard maxBytes > 0, text.utf8.count > maxBytes else { return text }
        let ellipsis = "…"
        let budget = max(0, maxBytes - ellipsis.utf8.count)
        var used = 0
        var lastIndex = text.startIndex
        var lastNewlineIndex: String.Index?
        var bytesAtLastNewline = 0

        for idx in text.indices {
            let ch = text[idx]
            let chBytes = ch.utf8.count
            if used + chBytes > budget { break }
            used += chBytes
            let nextIdx = text.index(after: idx)
            lastIndex = nextIdx
            if ch == "\n" {
                lastNewlineIndex = idx
                bytesAtLastNewline = used
            }
        }

        let cutoff: String.Index
        if let nl = lastNewlineIndex, budget - bytesAtLastNewline <= 160 {
            cutoff = nl
        } else {
            cutoff = lastIndex
        }
        return String(text[..<cutoff]).trimmingCharacters(in: .whitespacesAndNewlines) + ellipsis
    }
}
