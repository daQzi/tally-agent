import Foundation

public enum BotConversationGroupMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case byApp
    case byProject

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .byApp: return "按 App"
        case .byProject: return "按项目"
        }
    }
}

public struct BotAppConversationGroup: Identifiable, Sendable {
    public let id: String
    public let displayName: String
    public let isStandalone: Bool
    public let items: [BotArtifact]
    public let unreadCount: Int
    public let activeRunCount: Int
    public let latestActivityAt: Date

    public init(
        id: String,
        displayName: String,
        isStandalone: Bool,
        items: [BotArtifact],
        unreadCount: Int,
        activeRunCount: Int,
        latestActivityAt: Date
    ) {
        self.id = id
        self.displayName = displayName
        self.isStandalone = isStandalone
        self.items = items
        self.unreadCount = unreadCount
        self.activeRunCount = activeRunCount
        self.latestActivityAt = latestActivityAt
    }
}

public enum BotConversationGrouping {
    public static let standaloneGroupKey = "__standalone__"

    public static func groupKeyAndName(for artifact: BotArtifact) -> (key: String, name: String, isStandalone: Bool) {
        let trimmed = artifact.app.trimmingCharacters(in: .whitespacesAndNewlines)
        if artifact.isConversation || trimmed.isEmpty || trimmed == "Tally" {
            return (standaloneGroupKey, "独立对话", true)
        }
        return (trimmed.lowercased(), trimmed, false)
    }

    public static func latestActivity(for artifact: BotArtifact) -> Date {
        let latestEvent = artifact.events.map(\.at).max()
        let latestExchange = artifact.exchanges.map(\.at).max()
        return [artifact.started, latestEvent, latestExchange].compactMap { $0 }.max() ?? artifact.started
    }

    public static func rowTitle(for artifact: BotArtifact, insideAppGroup: Bool) -> String {
        let base = artifact.conversationTitle
        guard insideAppGroup, !artifact.isConversation else { return base }
        let trimmedApp = artifact.app.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedApp.isEmpty else { return base }
        let prefix = trimmedApp + " · "
        if base.hasPrefix(prefix) {
            let stripped = String(base.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !stripped.isEmpty { return stripped }
        }
        return base
    }

    public static func groupByApp(
        _ artifacts: [BotArtifact],
        activeRunIDs: Set<UUID>
    ) -> [BotAppConversationGroup] {
        var buckets: [String: (displayName: String, isStandalone: Bool, items: [BotArtifact])] = [:]
        for artifact in artifacts {
            let info = groupKeyAndName(for: artifact)
            if var existing = buckets[info.key] {
                existing.items.append(artifact)
                buckets[info.key] = existing
            } else {
                buckets[info.key] = (info.name, info.isStandalone, [artifact])
            }
        }

        let groups = buckets.map { key, bucket -> BotAppConversationGroup in
            let sortedItems = bucket.items.sorted { lhs, rhs in
                let lhsUnread = lhs.pending.count
                let rhsUnread = rhs.pending.count
                if lhsUnread != rhsUnread { return lhsUnread > rhsUnread }
                let lhsActive = activeRunIDs.contains(lhs.id)
                let rhsActive = activeRunIDs.contains(rhs.id)
                if lhsActive != rhsActive { return lhsActive }
                let lhsDate = latestActivity(for: lhs)
                let rhsDate = latestActivity(for: rhs)
                if lhsDate != rhsDate { return lhsDate > rhsDate }
                return lhs.conversationTitle.localizedStandardCompare(rhs.conversationTitle) == .orderedAscending
            }
            let unreadCount = sortedItems.reduce(0) { $0 + $1.pending.count }
            let activeRunCount = sortedItems.filter { activeRunIDs.contains($0.id) }.count
            let latestAt = sortedItems.map(latestActivity(for:)).max() ?? .distantPast
            return BotAppConversationGroup(
                id: key,
                displayName: bucket.displayName,
                isStandalone: bucket.isStandalone,
                items: sortedItems,
                unreadCount: unreadCount,
                activeRunCount: activeRunCount,
                latestActivityAt: latestAt
            )
        }

        return groups.sorted { lhs, rhs in
            if lhs.unreadCount != rhs.unreadCount { return lhs.unreadCount > rhs.unreadCount }
            if lhs.activeRunCount != rhs.activeRunCount { return lhs.activeRunCount > rhs.activeRunCount }
            if lhs.isStandalone != rhs.isStandalone { return !lhs.isStandalone }
            if lhs.latestActivityAt != rhs.latestActivityAt { return lhs.latestActivityAt > rhs.latestActivityAt }
            return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
        }
    }
}
