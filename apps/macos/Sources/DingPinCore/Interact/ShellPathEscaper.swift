import Foundation

/// POSIX shell-safe path escaper for Drop-to-Source file and screenshot drops into background terminals.
public enum ShellPathEscaper {
    private static let safeChars = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/._-:@+="
    )

    public static func escapeSinglePath(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let needsQuotes = trimmed.unicodeScalars.contains { !safeChars.contains($0) }
        guard needsQuotes else { return trimmed }

        let escaped = trimmed.replacingOccurrences(of: "'", with: "'\\''")
        return "'\(escaped)'"
    }

    /// Formats one or more dropped file paths with shell escaping and a trailing space
    /// (without appending Return so the user can inspect or add prompt context first).
    public static func formatPathsForTerminal(_ paths: [String]) -> String {
        let escaped = paths
            .map { escapeSinglePath($0) }
            .filter { !$0.isEmpty }
        guard !escaped.isEmpty else { return "" }
        return escaped.joined(separator: " ") + " "
    }
}
