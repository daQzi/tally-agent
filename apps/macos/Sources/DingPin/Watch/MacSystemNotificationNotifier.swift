import AppKit
import DingPinCore
import Foundation
@preconcurrency import UserNotifications

/// Posts macOS native UserNotification banners for Watch alerts and brings up the source window on click.
@MainActor
public final class MacSystemNotificationNotifier: NSObject, UNUserNotificationCenterDelegate {
    public static let shared = MacSystemNotificationNotifier()

    var onOpenBot: ((UUID, UUID) -> Void)?
    var onOpenHookEvent: ((UUID) -> Void)?
    public var onLocatePin: ((UUID) -> Void)?

    private var hasConfigured = false
    private var authorizationRequested = false

    private static var canUseUserNotifications: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    private override init() {
        super.init()
    }

    public func configureIfPossible() {
        guard Self.canUseUserNotifications, !hasConfigured else { return }
        hasConfigured = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        requestAuthorizationIfNeeded(center: center)
    }

    public func postWatchAlert(
        pinID: UUID,
        appName: String,
        headline: String,
        body: String,
        severity: WatchAlertSeverity, runID: UUID? = nil, eventID: UUID? = nil
    ) {
        guard Self.canUseUserNotifications else { return }
        configureIfPossible()
        let center = UNUserNotificationCenter.current()

        let content = UNMutableNotificationContent()
        content.title = "[\(appName)] \(headline)"
        let cleanBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        content.body = cleanBody.isEmpty ? "检测到异常变化，点击通知立即跳回原应用处理" : String(cleanBody.prefix(240))
        content.sound = .default
        content.userInfo = [
            "pinID": pinID.uuidString,
            "severity": severity.rawValue
        ]
        if let runID, let eventID {
            content.userInfo["runID"] = runID.uuidString
            content.userInfo["eventID"] = eventID.uuidString
        } else if let eventID {
            content.userInfo["eventID"] = eventID.uuidString
            content.userInfo["isAgentHook"] = true
        }
        if severity == .critical {
            content.interruptionLevel = .timeSensitive
        }

        let identifier = "dingpin-watch-\(pinID.uuidString)-\(UUID().uuidString.prefix(8))"
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        Task {
            do {
                try await center.add(request)
            } catch {
                DiagnosticLogger.app.error("UNUserNotificationCenter.add failed: \(error.localizedDescription)")
            }
        }
    }

    func dismissBotAlerts(_ events: Set<UUID>) {
        guard Self.canUseUserNotifications else { return }
        let ids = Set(events.map(\.uuidString))
        let center = UNUserNotificationCenter.current()
        Task {
            let notifications = await center.deliveredNotifications()
            let matching = notifications.compactMap { item -> String? in
                guard let id = item.request.content.userInfo["eventID"] as? String, ids.contains(id) else { return nil }
                return item.request.identifier
            }
            if !matching.isEmpty {
                center.removeDeliveredNotifications(withIdentifiers: matching)
            }
        }
    }

    private func requestAuthorizationIfNeeded(center: UNUserNotificationCenter) {
        guard !authorizationRequested else { return }
        authorizationRequested = true
        Task {
            do {
                let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
                DiagnosticLogger.app.info("macOS notification authorization granted=\(granted)")
            } catch {
                DiagnosticLogger.app.error("UNUserNotificationCenter authorization error: \(error.localizedDescription)")
            }
        }
    }

    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        let run = (info["runID"] as? String).flatMap(UUID.init(uuidString:))
        let event = (info["eventID"] as? String).flatMap(UUID.init(uuidString:))
        let pinIDString = response.notification.request.content.userInfo["pinID"] as? String
        let pinID = pinIDString.flatMap(UUID.init(uuidString:))
        Task { @MainActor in
            if info["isAgentHook"] as? Bool == true, let event {
                // Jump straight to the originating IDE/terminal without flashing Tally to front first.
                MacSystemNotificationNotifier.shared.onOpenHookEvent?(event)
            } else {
                NSApp?.activate(ignoringOtherApps: true)
                if let run, let event { MacSystemNotificationNotifier.shared.onOpenBot?(run, event) }
                else if let pinID {
                    MacSystemNotificationNotifier.shared.onLocatePin?(pinID)
                }
            }
        }
        completionHandler()
    }
}
