import DingPinCore
import Foundation

/// Dispatches direct local Webhook notifications (Feishu / WeCom / Bark / Telegram / Generic JSON)
/// and optional macOS Shortcuts execution without any DingPin backend server.
public final class WebhookDispatcher: @unchecked Sendable {
    private let session: URLSession

    public init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 8.0
        cfg.timeoutIntervalForResource = 10.0
        self.session = URLSession(configuration: cfg)
    }

    public func dispatch(
        alert: WatchAlertEvent,
        config: WebhookConfig,
        remoteURL: String? = nil,
        hideDetails: Bool = false
    ) {
        if let payload = WebhookPayloadBuilder.buildRequest(config: config, alert: alert, remoteURL: remoteURL, hideDetails: hideDetails) {
            Task.detached(priority: .utility) { [session] in
                do {
                    _ = try await Self.execute(requestSpec: payload, session: session)
                    DiagnosticLogger.capture.info("Webhook delivered (\(config.provider.rawValue)) for pin \(alert.pinID)")
                } catch {
                    DiagnosticLogger.capture.warning("Webhook delivery failed: \(error.localizedDescription)")
                }
            }
        }

        let shortcut = config.shortcutsName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !shortcut.isEmpty {
            let safeAlert: WatchAlertEvent
            if hideDetails {
                safeAlert = WatchAlertEvent(
                    id: alert.id,
                    pinID: alert.pinID,
                    pinTitle: alert.pinTitle,
                    ruleKind: alert.ruleKind,
                    severity: alert.severity,
                    headline: "有新的关注提醒",
                    ocrExcerpt: "",
                    triggeredAt: alert.triggeredAt
                )
            } else {
                safeAlert = alert
            }
            Task.detached(priority: .utility) {
                Self.runShortcut(name: shortcut, alert: safeAlert)
            }
        }
    }

    public func sendTest(config: WebhookConfig, sampleRemoteURL: String? = nil) async -> Result<String, Error> {
        let sample = WatchAlertEvent(
            pinID: UUID(),
            pinTitle: "Tally Test",
            ruleKind: .awaitingConfirmation,
            severity: .info,
            headline: "Tally local webhook connection test",
            ocrExcerpt: "Sent directly from your Mac ($0 cloud relay).",
            triggeredAt: Date()
        )
        return await dispatchEvent(
            sample,
            config: config,
            remoteURL: sampleRemoteURL,
            emptyConfigMessage: "Select a Webhook provider and valid HTTP(S) URL first."
        )
    }

    /// 推送听窗纪要或跟进邮件摘要到本机配置的 Webhook / 快捷指令（直连发送，零中转）
    public func sendNote(
        title: String,
        headline: String,
        bodyExcerpt: String,
        config: WebhookConfig
    ) async -> Result<String, Error> {
        let event = WatchAlertEvent(
            pinID: UUID(),
            pinTitle: title,
            ruleKind: .idleCompletion,
            severity: .info,
            headline: headline,
            ocrExcerpt: String(bodyExcerpt.prefix(1500)),
            triggeredAt: Date()
        )
        return await dispatchEvent(
            event,
            config: config,
            remoteURL: nil,
            emptyConfigMessage: "尚未配置 Webhook 渠道或地址，请先在「设置 -> 盯屏与提醒」配置飞书/企微/Bark 等。"
        )
    }

    private func dispatchEvent(
        _ event: WatchAlertEvent,
        config: WebhookConfig,
        remoteURL: String?,
        emptyConfigMessage: String
    ) async -> Result<String, Error> {
        if let payload = WebhookPayloadBuilder.buildRequest(config: config, alert: event, remoteURL: remoteURL) {
            do {
                let code = try await Self.execute(requestSpec: payload, session: session)
                return .success("HTTP \(code) OK")
            } catch {
                return .failure(error)
            }
        }
        let shortcut = config.shortcutsName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !shortcut.isEmpty {
            Self.runShortcut(name: shortcut, alert: event)
            return .success("已触发快捷指令「\(shortcut)」")
        }
        return .failure(NSError(
            domain: "app.tally.webhook",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: emptyConfigMessage]
        ))
    }

    private static func execute(requestSpec: WebhookHTTPRequest, session: URLSession) async throws -> Int {
        var req = URLRequest(url: requestSpec.url)
        req.httpMethod = requestSpec.method
        req.httpBody = requestSpec.body
        for (k, v) in requestSpec.headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        let (_, response) = try await session.data(for: req)
        let httpStatus = (response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(httpStatus) else {
            throw NSError(
                domain: "app.tally.webhook",
                code: httpStatus,
                userInfo: [NSLocalizedDescriptionKey: "Webhook returned HTTP \(httpStatus)"]
            )
        }
        return httpStatus
    }

    private static func runShortcut(name: String, alert: WatchAlertEvent) {
        let shortcutsExe = "/usr/bin/shortcuts"
        guard FileManager.default.isExecutableFile(atPath: shortcutsExe) else { return }

        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("dingpin-shortcut-\(UUID().uuidString).txt")
        let fullBody = (alert.markdownBody?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? alert.ocrExcerpt
        let content = fullBody.isEmpty ? "[\(alert.pinTitle)] \(alert.headline)" : "[\(alert.pinTitle)] \(alert.headline)\n\n\(fullBody)"
        try? content.write(to: tempFile, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: shortcutsExe)
        proc.arguments = ["run", name, "--input-path", tempFile.path]
        try? proc.run()
        proc.waitUntilExit()
    }
}
