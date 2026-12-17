import DingPinCore
import Foundation

public enum WatchTimelineFilter: String, CaseIterable, Identifiable {
    case all
    case ai
    case rules

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return "全部事件"
        case .ai: return "AI 建议"
        case .rules: return "规则 / 抓拍"
        }
    }
}

public enum WatchTimelineItem: Identifiable, Equatable {
    case ruleOrSnapshot(
        id: UUID,
        pinID: UUID,
        appName: String,
        ruleKind: WatchRuleKind,
        severity: WatchAlertSeverity,
        timestamp: Date,
        headline: String,
        ocrExcerpt: String,
        markdownBody: String?,
        snapshotURL: URL?
    )
    case userQuestion(
        id: UUID,
        pinID: UUID,
        timestamp: Date,
        text: String,
        attachedFrame: Bool
    )
    case aiSuggestion(
        id: UUID,
        pinID: UUID,
        appName: String,
        alert: WatchAlertEvent,
        snapshotURL: URL?,
        executionReceipt: String?
    )

    public var id: String {
        switch self {
        case let .ruleOrSnapshot(id, _, _, _, _, _, _, _, _, _): return "wr-\(id.uuidString)"
        case let .userQuestion(id, _, _, _, _): return "wu-\(id.uuidString)"
        case let .aiSuggestion(id, _, _, _, _, _): return "wa-\(id.uuidString)"
        }
    }

    public var pinID: UUID {
        switch self {
        case let .ruleOrSnapshot(_, pinID, _, _, _, _, _, _, _, _): return pinID
        case let .userQuestion(_, pinID, _, _, _): return pinID
        case let .aiSuggestion(_, pinID, _, _, _, _): return pinID
        }
    }

    public var timestamp: Date {
        switch self {
        case let .ruleOrSnapshot(_, _, _, _, _, timestamp, _, _, _, _): return timestamp
        case let .userQuestion(_, _, timestamp, _, _): return timestamp
        case let .aiSuggestion(_, _, _, alert, _, _): return alert.triggeredAt
        }
    }

    public var formattedWallClockTime: String {
        Self.clockFormatter.string(from: timestamp)
    }

    private static let clockFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        return df
    }()
}

@Observable
@MainActor
public final class WatchPinSessionState: Identifiable {
    public let id: UUID
    public var pinID: UUID { id }
    public var appName: String
    public var title: String
    public var bundleID: String
    public var appProfile: AppContextProfile
    public var watchConfig: WatchRuleConfig
    public var isAnalyzingAIVision: Bool = false
    public var aiCallsThisHour: Int = 0
    public var elapsedSeconds: Int = 0
    public var watchStartedAt: Date?
    fileprivate(set) var unreadIDs = Set<String>()
    public var unreadCount: Int { min(99, unreadIDs.count) }
    public var highestUnreadSeverity: WatchAlertSeverity? {
        let severities = timelineItems.compactMap { item -> WatchAlertSeverity? in
            guard unreadIDs.contains(item.id) else { return nil }
            switch item {
            case let .ruleOrSnapshot(_, _, _, _, severity, _, _, _, _, _): return severity
            case let .aiSuggestion(_, _, _, alert, _, _): return alert.severity
            case .userQuestion: return nil
            }
        }
        return severities.contains(.critical) ? .critical : severities.contains(.warning) ? .warning : severities.last
    }
    public var latestUnreadHeadline: String? {
        guard let item = timelineItems.last(where: { unreadIDs.contains($0.id) }) else { return nil }
        switch item {
        case let .ruleOrSnapshot(_, _, _, _, _, _, headline, _, _, _): return headline
        case let .aiSuggestion(_, _, _, alert, _, _): return alert.headline
        case .userQuestion: return nil
        }
    }
    public var timelineItems: [WatchTimelineItem] = []
    private(set) var localItemIDs: Set<String> = []
    fileprivate var botProfiles: [String: UUID] = [:]
    var hasIndependentAlerts: Bool { unreadIDs.contains { botProfiles[$0] == nil } }
    var sharedTimeline: [WatchTimelineItem] { timelineItems.filter { !localItemIDs.contains($0.id) && botProfiles[$0.id] == nil } }
    func remoteTimeline(control: Bool) -> [WatchTimelineItem] {
        control ? timelineItems.filter { !localItemIDs.contains($0.id) } : sharedTimeline
    }

    func recordVisibility(_ item: WatchTimelineItem) {
        if case .ruleOrSnapshot = item, !watchConfig.aiVision.isEnabled { localItemIDs.insert(item.id) }
        if localItemIDs.count > 120 { localItemIDs.formIntersection(timelineItems.map(\.id)) }
    }
    public var capturedScreenSnippets: [String] = []
    public var customGoalDraft: String = ""

    public var isWatching: Bool {
        watchConfig.hasAnyActiveRule
    }

    public var elapsedClockText: String {
        let h = elapsedSeconds / 3600
        let m = (elapsedSeconds % 3600) / 60
        let s = elapsedSeconds % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    public init(
        pinID: UUID,
        appName: String,
        title: String,
        bundleID: String,
        appProfile: AppContextProfile,
        watchConfig: WatchRuleConfig,
        aiCallsThisHour: Int = 0
    ) {
        self.id = pinID
        self.appName = appName
        self.title = title
        self.bundleID = bundleID
        self.appProfile = appProfile
        self.watchConfig = watchConfig
        self.aiCallsThisHour = aiCallsThisHour
    }
}

/// Multi-App Unified Watch Hub store backing the single floating `WatchDrawerPanel`
/// so users watching 2+ apps never drown in overlapping watch panels.
@Observable
@MainActor
public final class WatchHubStore {
    public var entries: [WatchPinSessionState] = []
    public var selectedScope: WatchHubScope = .all
    public var isDrawerVisible: Bool = false {
        didSet {
            if isDrawerVisible != oldValue {
                refreshElapsedClocks()
                syncTicker()
            }
        }
    }
    public var isDrawerMinimized: Bool = false {
        didSet {
            if isDrawerMinimized != oldValue {
                refreshElapsedClocks()
                syncTicker()
            }
        }
    }
    public var isInlineSettingsOpen: Bool = false

    private var tickerTask: Task<Void, Never>?

    public init() {}

    public var effectiveScope: WatchHubScope {
        if entries.count <= 1 {
            return entries.first.map { .pin($0.id) } ?? .all
        }
        if case let .pin(id) = selectedScope, !entries.contains(where: { $0.id == id }) {
            return .all
        }
        return selectedScope
    }

    public var activeSingleEntry: WatchPinSessionState? {
        switch effectiveScope {
        case .all:
            return entries.count == 1 ? entries.first : nil
        case let .pin(id):
            return entries.first(where: { $0.id == id })
        }
    }

    public var totalUnreadCount: Int {
        entries.reduce(0) { $0 + $1.unreadCount }
    }

    public var activeWatchingCount: Int {
        entries.filter(\.isWatching).count
    }

    public var primaryTimerText: String {
        if let single = activeSingleEntry {
            return single.elapsedClockText
        }
        if let maxSec = entries.filter(\.isWatching).map(\.elapsedSeconds).max() {
            let m = (maxSec % 3600) / 60
            let s = maxSec % 60
            return String(format: "%02d:%02d", m, s)
        }
        return "00:00"
    }

    public var highestUnreadSeverity: WatchAlertSeverity? {
        let severities = entries.filter { $0.unreadCount > 0 }.compactMap(\.highestUnreadSeverity)
        if severities.contains(.critical) { return .critical }
        if severities.contains(.warning) { return .warning }
        if severities.contains(.info) { return .info }
        return severities.first
    }

    public var collapsedTickerText: String {
        let unreadEntries = entries.filter { $0.unreadCount > 0 }
        guard !unreadEntries.isEmpty else { return "" }
        if unreadEntries.count == 1, let single = unreadEntries.first {
            let head = single.latestUnreadHeadline ?? "收到盯屏建议"
            return "\(single.appName)：\(head) · 点开处理"
        }
        let summary = unreadEntries.prefix(3).map { "\($0.title)(\($0.unreadCount))" }.joined(separator: " · ")
        let headline = unreadEntries.first?.latestUnreadHeadline ?? "点击展开"
        return "\(summary)｜\(headline)"
    }

    public func upsertEntry(
        pinID: UUID,
        appName: String,
        title: String,
        bundleID: String,
        appProfile: AppContextProfile,
        watchConfig: WatchRuleConfig,
        aiCallsThisHour: Int = 0
    ) {
        if let existing = entries.first(where: { $0.id == pinID }) {
            let wasWatching = existing.isWatching
            existing.appName = appName
            existing.title = title
            existing.bundleID = bundleID
            existing.appProfile = appProfile
            existing.watchConfig = watchConfig
            existing.aiCallsThisHour = aiCallsThisHour
            if !wasWatching && existing.isWatching {
                existing.watchStartedAt = Date()
                existing.elapsedSeconds = 0
            }
            if !existing.isWatching {
                existing.watchStartedAt = nil
                existing.elapsedSeconds = 0
            }
        } else {
            let created = WatchPinSessionState(
                pinID: pinID,
                appName: appName,
                title: title,
                bundleID: bundleID,
                appProfile: appProfile,
                watchConfig: watchConfig,
                aiCallsThisHour: aiCallsThisHour
            )
            if created.isWatching {
                created.watchStartedAt = Date()
            }
            entries.append(created)
            if entries.count == 1 {
                selectedScope = .pin(pinID)
            }
        }
        syncTicker()
    }

    public func removeEntry(pinID: UUID) {
        entries.removeAll { $0.id == pinID }
        if case let .pin(id) = selectedScope, id == pinID {
            selectedScope = entries.count == 1 ? .pin(entries[0].id) : .all
        }
        if entries.isEmpty {
            isDrawerVisible = false
            isInlineSettingsOpen = false
        }
        syncTicker()
    }

    public func appendAlert(
        _ alert: WatchAlertEvent,
        snapshotURL: URL?,
        markUnread: Bool,
        for pinID: UUID,
        sharedBot: UUID? = nil
    ) {
        guard let entry = entries.first(where: { $0.id == pinID }) else { return }

        let item: WatchTimelineItem
        if alert.ruleKind == .aiVision || !alert.aiSuggestedActions.isEmpty || (alert.aiSummary?.isEmpty == false) {
            item = .aiSuggestion(
                id: alert.id,
                pinID: pinID,
                appName: entry.title,
                alert: alert,
                snapshotURL: snapshotURL,
                executionReceipt: nil
            )
        } else {
            item = .ruleOrSnapshot(
                id: alert.id,
                pinID: pinID,
                appName: entry.title,
                ruleKind: alert.ruleKind,
                severity: alert.severity,
                timestamp: alert.triggeredAt,
                headline: alert.headline,
                ocrExcerpt: alert.ocrExcerpt,
                markdownBody: alert.markdownBody,
                snapshotURL: snapshotURL
            )
        }

        entry.timelineItems.append(item)
        if let sharedBot { entry.botProfiles[item.id] = sharedBot }
        else { entry.recordVisibility(item) }
        if entry.timelineItems.count > 120 {
            entry.timelineItems.removeFirst(entry.timelineItems.count - 120)
            entry.unreadIDs.formIntersection(entry.timelineItems.map(\.id))
        }
        if entry.botProfiles.count > 120 {
            let ids = Set(entry.timelineItems.map(\.id))
            entry.botProfiles = entry.botProfiles.filter { ids.contains($0.key) }
        }
        if markUnread { entry.unreadIDs.insert(item.id) }
    }

    func markBotAlertsRead(_ ids: Set<String>) {
        for entry in entries { entry.unreadIDs.subtract(ids) }
    }

    func forgetBotAlerts(profile: UUID? = nil, ids: Set<String> = []) {
        for entry in entries {
            let removed = Set(entry.botProfiles.compactMap { key, owner in owner == profile || ids.contains(key) ? key : nil })
            guard !removed.isEmpty else { continue }
            entry.timelineItems.removeAll { removed.contains($0.id) }
            entry.unreadIDs.subtract(removed)
            entry.botProfiles = entry.botProfiles.filter { !removed.contains($0.key) }
        }
    }

    public func appendUserQuestion(
        _ text: String,
        attachedFrame: Bool = true,
        for pinID: UUID
    ) {
        guard let entry = entries.first(where: { $0.id == pinID }) else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let item = WatchTimelineItem.userQuestion(
            id: UUID(),
            pinID: pinID,
            timestamp: Date(),
            text: trimmed,
            attachedFrame: attachedFrame
        )
        entry.timelineItems.append(item)
        if entry.timelineItems.count > 120 {
            entry.timelineItems.removeFirst(entry.timelineItems.count - 120)
            entry.unreadIDs.formIntersection(entry.timelineItems.map(\.id))
        }
    }

    public func markExecutionReceipt(_ receipt: String, forPinID pinID: UUID, alertID: UUID? = nil) {
        guard let entry = entries.first(where: { $0.id == pinID }) else { return }
        if let idx = entry.timelineItems.lastIndex(where: { item in
            guard case let .aiSuggestion(id, _, _, _, _, _) = item else { return false }
            return alertID == nil || id == alertID
        }) {
            if case let .aiSuggestion(id, pID, appName, alert, snapURL, _) = entry.timelineItems[idx] {
                entry.timelineItems[idx] = .aiSuggestion(
                    id: id,
                    pinID: pID,
                    appName: appName,
                    alert: alert,
                    snapshotURL: snapURL,
                    executionReceipt: receipt
                )
            }
        }
    }

    func markRead(pinID: UUID, entryID: String) {
        entries.first(where: { $0.id == pinID })?.unreadIDs.remove(entryID)
    }

    public func markRead(scope: WatchHubScope) {
        switch scope {
        case .all:
            for entry in entries {
                entry.unreadIDs.removeAll()
            }
        case let .pin(id):
            if let entry = entries.first(where: { $0.id == id }) {
                entry.unreadIDs.removeAll()
            }
        }
    }

    public func mostUrgentUnreadPinID() -> UUID? {
        if let crit = entries.first(where: { $0.unreadCount > 0 && $0.highestUnreadSeverity == .critical }) {
            return crit.id
        }
        return entries.first(where: { $0.unreadCount > 0 })?.id
    }

    public func visibleTimelineItems(filter: WatchTimelineFilter) -> [WatchTimelineItem] {
        let sourceEntries: [WatchPinSessionState]
        switch effectiveScope {
        case .all:
            sourceEntries = entries
        case let .pin(id):
            sourceEntries = entries.filter { $0.id == id }
        }

        let merged = sourceEntries.flatMap(\.timelineItems).filter { item in
            switch (filter, item) {
            case (.all, _):
                return true
            case (.ai, .aiSuggestion), (.ai, .userQuestion):
                return true
            case (.rules, .ruleOrSnapshot):
                return true
            default:
                return false
            }
        }

        return merged.sorted { lhs, rhs in
            if lhs.timestamp == rhs.timestamp {
                return lhs.id < rhs.id
            }
            return lhs.timestamp < rhs.timestamp
        }
    }

    private func refreshElapsedClocks(now: Date = Date()) {
        for entry in entries where entry.isWatching {
            if let started = entry.watchStartedAt {
                entry.elapsedSeconds = max(0, Int(now.timeIntervalSince(started)))
            }
        }
    }

    private func syncTicker() {
        let shouldTick = isDrawerVisible && !isDrawerMinimized && entries.contains(where: \.isWatching)
        if shouldTick && tickerTask == nil {
            tickerTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    guard let self, !Task.isCancelled, self.isDrawerVisible, !self.isDrawerMinimized else { break }
                    var anyActive = false
                    let now = Date()
                    for entry in self.entries where entry.isWatching {
                        if let started = entry.watchStartedAt {
                            entry.elapsedSeconds = max(0, Int(now.timeIntervalSince(started)))
                        } else {
                            entry.elapsedSeconds += 1
                        }
                        anyActive = true
                    }
                    if !anyActive {
                        break
                    }
                }
                self?.tickerTask = nil
            }
        } else if !shouldTick {
            tickerTask?.cancel()
            tickerTask = nil
        }
    }
}
