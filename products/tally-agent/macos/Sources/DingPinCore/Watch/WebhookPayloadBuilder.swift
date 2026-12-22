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
        let summary = "[\(safePinTitle)] \(safeHeadline)"
        let detail = safeExcerpt.isEmpty ? summary : "\(summary)\n\(safeExcerpt)"

        if config.provider == .ntfy {
            var body = safeExcerpt.isEmpty ? safeHeadline : "\(safeHeadline)\n\(safeExcerpt)"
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
            if !safeExcerpt.isEmpty {
                content += "\n\n`\(safeExcerpt)`"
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
                "body": safeExcerpt.isEmpty ? safeHeadline : "\(safeHeadline) — \(safeExcerpt)",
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
}
