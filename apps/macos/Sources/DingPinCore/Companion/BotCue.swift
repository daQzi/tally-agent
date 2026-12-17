import Foundation

public extension BotArtifact {
    /// Manual analysis may follow a missed question. Never send the microphone,
    /// a window title that happens to match, or a previous suggestion as speech.
    var latestCueSpeech: ObservationEvent? {
        events.last { event in
            event.source == app + "声音" && event.pinID == nil && event.image == nil && !event.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}

/// A compact glance at a response. Expansion always displays the full original.
public struct BotCueContent: Sendable {
    public let lead: String
    public let points: [String]

    public init(_ answer: String) {
        let lines = answer.split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
        lead = lines.first ?? ""
        let rest = lines.dropFirst()
        if let line = rest.first, line.contains("·") {
            points = Array(line.split(separator: "·").map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }.prefix(3))
        } else {
            // Some providers produce one bullet per line, even when asked for a single row.
            points = rest.prefix(3).map { line in
                guard ["- ", "• ", "* "].contains(where: line.hasPrefix) else { return line }
                return String(line.dropFirst(2))
            }
        }
    }
}
