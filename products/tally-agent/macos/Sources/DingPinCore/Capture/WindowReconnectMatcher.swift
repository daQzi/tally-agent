import Foundation

/// Reconnects pinned windows across sleep/wake cycles or app restarts using `windowID` and `bundleID + title`.
public enum WindowReconnectMatcher {
    public static func findBestMatch(
        target: PinSourceSpec,
        candidates: [WindowIdentity]
    ) -> WindowIdentity? {
        let sameApp = candidates.filter {
            $0.bundleID == target.bundleID &&
            $0.frame.width >= 50 &&
            $0.frame.height >= 50
        }
        guard !sameApp.isEmpty else { return nil }

        // Tier 1: Exact active CGWindowID within the same bundleID
        if let targetID = target.windowID,
           let exactID = sameApp.first(where: { $0.windowID == targetID }) {
            return exactID
        }

        let normalizedTargetTitle = normalizeTitle(target.windowTitle)

        // Tier 2: Exact normalized title match (prefer visible windows)
        if !normalizedTargetTitle.isEmpty {
            let exactTitles = sameApp
                .filter { normalizeTitle($0.title) == normalizedTargetTitle }
                .sorted { $0.isOnScreen && !$1.isOnScreen }
            if let hit = exactTitles.first {
                return hit
            }

            // Tier 3: Token Jaccard / prefix similarity >= 0.45 (handles mutable terminal paths/tabs)
            let targetTokens = tokens(from: normalizedTargetTitle)
            var bestCandidate: WindowIdentity?
            var bestScore = 0.44

            for candidate in sameApp {
                let candidateTitle = normalizeTitle(candidate.title)
                guard !candidateTitle.isEmpty else { continue }
                var score = jaccard(targetTokens, tokens(from: candidateTitle))
                if candidateTitle.hasPrefix(normalizedTargetTitle) || normalizedTargetTitle.hasPrefix(candidateTitle) {
                    score = max(score, 0.72)
                }
                if candidate.isOnScreen {
                    score += 0.05
                }
                if score > bestScore {
                    bestScore = score
                    bestCandidate = candidate
                }
            }
            if let bestCandidate {
                return bestCandidate
            }
        }

        // Tier 4: Single-window fallback for the same bundleID
        if sameApp.count == 1 {
            return sameApp[0]
        }

        return nil
    }

    private static func normalizeTitle(_ title: String) -> String {
        title
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    private static func tokens(from text: String) -> Set<String> {
        let parts = text.split { !$0.isLetter && !$0.isNumber }
        return Set(parts.map(String.init).filter { !$0.isEmpty })
    }

    private static func jaccard(_ a: Set<String>, _ b: Set<String>) -> Double {
        guard !a.isEmpty || !b.isEmpty else { return 0.0 }
        let intersection = a.intersection(b).count
        let union = a.union(b).count
        guard union > 0 else { return 0.0 }
        return Double(intersection) / Double(union)
    }
}

public enum BrowserTitleMatcher {
    private static let leadingBadgeRegex = try! NSRegularExpression(
        pattern: #"^(?:\(\s*\d+\+?\s*\)|\[\s*\d+\+?\s*\]|[（【]\s*\d+\+?\s*[）】]|[•●·*🔴🔔])\s*"#
    )
    private static let whitespaceRegex = try! NSRegularExpression(pattern: #"\s+"#)

    public static func normalize(_ title: String) -> String {
        var current = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !current.isEmpty else { return "" }
        for _ in 0..<4 {
            let ns = current as NSString
            let next = leadingBadgeRegex.stringByReplacingMatches(
                in: current,
                options: [],
                range: NSRange(location: 0, length: ns.length),
                withTemplate: ""
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            if next == current { break }
            current = next
        }
        let ns = current as NSString
        return whitespaceRegex.stringByReplacingMatches(
            in: current,
            options: [],
            range: NSRange(location: 0, length: ns.length),
            withTemplate: " "
        ).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let videoPlatformMarkers = [
        "_哔哩哔哩_bilibili", "- bilibili", "- youtube", "youtube",
        "腾讯课堂", "网易云课堂", "coursera", "慕课网", "极客时间", "udemy", "vimeo", "知乎视频"
    ]

    public static func sameVideoPlatform(expected: String, live: String) -> Bool {
        let normExpected = normalize(expected).lowercased()
        let normLive = normalize(live).lowercased()
        guard !normExpected.isEmpty, !normLive.isEmpty else { return false }
        return videoPlatformMarkers.contains { marker in
            normExpected.contains(marker) && normLive.contains(marker)
        }
    }

    public static func matches(expected: String, live: String) -> Bool {
        let normExpected = normalize(expected)
        let normLive = normalize(live)
        if normExpected.isEmpty || normLive.isEmpty {
            return expected.trimmingCharacters(in: .whitespacesAndNewlines)
                == live.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return normExpected == normLive
    }
}
