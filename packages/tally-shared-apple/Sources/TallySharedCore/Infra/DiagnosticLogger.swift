import Foundation
import OSLog

public enum DiagnosticLogger {
    public static let subsystem = "app.tally"

    public static let app = Logger(subsystem: subsystem, category: "app")
    public static let capture = Logger(subsystem: subsystem, category: "capture")
    public static let hotkey = Logger(subsystem: subsystem, category: "hotkey")
    public static let power = Logger(subsystem: subsystem, category: "power")
    public static let ui = Logger(subsystem: subsystem, category: "ui")

    private static let redactions = [
        #"(?i)\b[a-z][a-z0-9+.-]*://[^\s，。；）]+"#,
        #"(?i)\b(?:pin|password|token|secret|authorization|api[_ -]?key)\s*[:=]\s*(?:Bearer\s+)?["']?[^\s"',，；）]+"#,
        #"(?i)\b(?:[a-z]{2,8}_rel_[a-f0-9]+|(?:[a-f0-9]{24,}))\b"#,
        #"(?<!\d)(?:\d{3}[- ]?){2}\d{3}(?!\d)"#,
        #"\b(?:\d{1,3}\.){3}\d{1,3}\b"#
    ]

    /// Exports the last 24 hours of in-process `OSLog` entries with user paths redacted
    /// into a timestamped `.log` file on the user's Desktop.
    public static func exportRedactedLog(networkSummary: String? = nil) throws -> URL {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let start = store.position(date: Date().addingTimeInterval(-86_400))
        let entries = try store.getEntries(at: start)

        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        let homePath = FileManager.default.homeDirectoryForCurrentUser.path
        let userName = NSUserName()

        var lines: [String] = [
            "Tally Redacted Diagnostic Log",
            "Generated: \(isoFormatter.string(from: Date()))",
            "OS: \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "App Version: \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0")",
            "----------------------------------------------------------------"
        ]

        var matchedCount = 0
        for entry in entries {
            guard let logEntry = entry as? OSLogEntryLog,
                  logEntry.subsystem == subsystem
            else { continue }

            matchedCount += 1
            var message = logEntry.composedMessage
            if !homePath.isEmpty {
                message = message.replacingOccurrences(of: homePath, with: "/Users/<redacted>")
            }
            if !userName.isEmpty {
                message = message.replacingOccurrences(of: "/Users/\(userName)", with: "/Users/<redacted>")
            }
            for pattern in redactions {
                message = message.replacingOccurrences(of: pattern, with: "[redacted]", options: .regularExpression)
            }
            lines.append("[\(isoFormatter.string(from: logEntry.date))] [\(logEntry.category)] \(message)")
        }

        if matchedCount == 0 {
            lines.append("(No subsystem log entries recorded in current session yet.)")
        }
        if let networkSummary { lines.append(networkSummary) }

        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
        let filenameSafeTimestamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let destination = desktop.appendingPathComponent("Tally-Diagnostic-\(filenameSafeTimestamp).log")
        let output = lines.joined(separator: "\n") + "\n"
        try output.write(to: destination, atomically: true, encoding: .utf8)
        app.info("Exported redacted diagnostic log (\(matchedCount) entries)")
        return destination
    }
}
