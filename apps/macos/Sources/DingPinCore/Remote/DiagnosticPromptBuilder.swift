import Foundation

/// Builds concise, secret-redacted troubleshooting prompts that developers can paste
/// straight into an AI coding assistant when diagnosing permission, unlock, or link issues.
public enum DiagnosticPromptBuilder {
    public struct Snapshot: Sendable, Equatable {
        public let platform: String
        public let appVersion: String
        public let scenario: String
        public let error: String
        public let statusLines: [String]
        public let docsURL: String

        public init(
            platform: String,
            appVersion: String,
            scenario: String,
            error: String,
            statusLines: [String],
            docsURL: String = "https://github.com/daQzi/tally-agent#readme"
        ) {
            self.platform = platform
            self.appVersion = appVersion
            self.scenario = scenario
            self.error = error
            self.statusLines = statusLines
            self.docsURL = docsURL
        }
    }

    private static let redactionPatterns: [(pattern: String, replacement: String)] = [
        (#"(?i)\b(Bearer\s+)[A-Za-z0-9._\-+/=]{8,}"#, "$1<redacted>"),
        (#"(?i)\b((?:access_|refresh_|relay_|auth_|session_)?token\s*[=:]\s*)[^\s&'"`,;)\]]+"#, "$1<redacted>"),
        (#"(?i)\b((?:password|passwd|pwd|pin|secret|apikey|api_key)\s*[=:]\s*)[^\s&'"`,;)\]]+"#, "$1<redacted>"),
        (#"(?i)(Authorization\s*:\s*)[^\r\n]+"#, "$1<redacted>")
    ]

    public static func redact(_ text: String) -> String {
        var result = text
        for entry in redactionPatterns {
            guard let regex = try? NSRegularExpression(pattern: entry.pattern) else { continue }
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(
                in: result,
                options: [],
                range: range,
                withTemplate: entry.replacement
            )
        }
        return result
    }

    public static func buildPrompt(_ snapshot: Snapshot, chinese: Bool = true) -> String {
        let cleanScenario = redact(snapshot.scenario.trimmingCharacters(in: .whitespacesAndNewlines))
        let cleanError = redact(snapshot.error.trimmingCharacters(in: .whitespacesAndNewlines))
        let cleanStatus = snapshot.statusLines
            .map { redact($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n- ")

        if chinese {
            var lines: [String] = [
                "请帮我排查 Tally Agent 遇到的以下问题（已自动脱敏）：",
                "平台: \(redact(snapshot.platform))",
                "版本: \(redact(snapshot.appVersion))",
                "场景: \(cleanScenario.isEmpty ? "常规运行" : cleanScenario)"
            ]
            if !cleanError.isEmpty {
                lines.append("现象/错误: \(cleanError)")
            }
            if !cleanStatus.isEmpty {
                lines.append("运行状态:\n- \(cleanStatus)")
            }
            if !snapshot.docsURL.isEmpty {
                lines.append("参考文档: \(snapshot.docsURL)")
            }
            return lines.joined(separator: "\n")
        }

        var lines: [String] = [
            "Please help troubleshoot this Tally Agent issue (secrets redacted):",
            "Platform: \(redact(snapshot.platform))",
            "Version: \(redact(snapshot.appVersion))",
            "Scenario: \(cleanScenario.isEmpty ? "General" : cleanScenario)"
        ]
        if !cleanError.isEmpty {
            lines.append("Error: \(cleanError)")
        }
        if !cleanStatus.isEmpty {
            lines.append("Status:\n- \(cleanStatus)")
        }
        if !snapshot.docsURL.isEmpty {
            lines.append("Docs: \(snapshot.docsURL)")
        }
        return lines.joined(separator: "\n")
    }
}
