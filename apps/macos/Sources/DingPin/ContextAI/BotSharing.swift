import DingPinCore
import Foundation

/// Only send display strings, never the underlying configuration.
struct BotLive: Codable, Hashable {
    let id, name, status, focus, result: String
    let paused, canAsk, canResume: Bool
    let profiles: [String: String]
    var pending: [CompanionController.OpenUUWatchTimelineDTO] = []
    var quickStart: String?
    var canUnshare = false
    var notes: String? = nil
    var recentEvents: [CompanionController.OpenUUWatchTimelineDTO]? = nil
}

/// Paired phones can list local tasks, but only a shared pin can expose a window or its content.
struct FollowStatus: Codable, Hashable {
    let id, bundleID, appName, template: String
    let paused, canRequest: Bool
}

extension AppState {
    var companionSessions: [PinSession] {
        sessions.filter { pin in
            !bots.temporary.contains(pin.id) || (companionController?.allowControl == true && bots.sharedRun(pin.id) != nil)
        }
    }
}

extension BotCenter {
    func followStatuses(excluding shared: Set<String>) -> [FollowStatus] {
        runs.compactMap { run in
            guard !run.finishing, run.phoneSyncEnabled, !shared.contains(run.id.uuidString) else { return nil }
            return FollowStatus(id: run.id.uuidString, bundleID: run.bundle, appName: run.artifact.app,
                                template: run.profile.template?.name ?? "", paused: run.paused,
                                canRequest: false)
        }
    }

    func canRequestSharing(_ run: BotRun) -> Bool {
        false
    }

    func phonePreset(_ pin: PinSession, keyword: String = "") -> BotProfile? {
        guard pin.botEligible, pin.captureState.isHealthyStreaming, sharedRun(pin.id) == nil,
              !pin.record.watchConfig.hasAnyActiveRule, pin.listenCoordinator?.isListening != true,
              pin.listenCoordinator?.isStarting != true else { return nil }
        let source = pin.record.source
        return BotProfile.phoneQuickStart(bundle: source.bundleID, name: source.appName, keyword: keyword)
    }

    private func remoteProfiles(_ pin: PinSession) -> [BotProfile] {
        guard pin.botEligible, pin.captureState.isHealthyStreaming, current(pin.id) == nil,
              !pin.record.watchConfig.hasAnyActiveRule else { return [] }
        return profiles.filter { $0.share && $0.ready && !($0.audio && $0.mic) && $0.apps.contains(pin.record.source.bundleID) }
    }

    func sharedState(_ pin: PinSession) -> BotLive? {
        if let run = sharedRun(pin.id) {
            let alerts = run.artifact.pending.filter { $0.pinID == pin.id }.suffix(30)
            let trimmedNotes = run.artifact.notes.trimmingCharacters(in: .whitespacesAndNewlines)
            return BotLive(id: run.finishing ? "" : run.id.uuidString, name: run.profile.name,
                status: (run.paused && run.profile.mic && run.profile.audio ? "麦克风需在电脑上继续" : run.status) + " · \(run.targets.count) 窗 " + run.error, focus: String(run.focus.prefix(600)),
                result: run.artifact.excerpt, paused: run.paused, canAsk: !run.profile.local, canResume: !run.profile.audio || !run.profile.mic, profiles: [:],
                pending: alerts.map { item in
                    .init(timestampMs: Int64(item.at.timeIntervalSince1970 * 1000), id: "wr-" + item.id.uuidString,
                          kind: "rule", timeText: item.at.formatted(date: .omitted, time: .shortened),
                          headline: item.title ?? run.profile.name,
                          summary: item.previewText, markdown: item.bodyMarkdown,
                          severity: item.severity ?? "info", imageBase64: nil)
                }, canUnshare: false,
                notes: trimmedNotes.isEmpty ? nil : String(trimmedNotes.prefix(4500)),
                recentEvents: run.artifact.recentTimelineDTOs(for: pin.id, fallbackTitle: run.profile.name))
        }
        let available = Dictionary(uniqueKeysWithValues: remoteProfiles(pin).map { ($0.id.uuidString, $0.name) })
        let previous = sharedRecords[pin.id].flatMap { key in records.first { $0.id == key.record } }
        let quick = phonePreset(pin)?.phoneSummary
        guard !available.isEmpty || previous != nil || quick != nil else { return nil }
        let prevNotes = previous?.notes.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return BotLive(id: "", name: previous?.title ?? "", status: previous == nil ? "" : "已结束", focus: "",
            result: previous?.excerpt ?? "", paused: false, canAsk: false, canResume: false, profiles: available, quickStart: quick,
            notes: prevNotes.isEmpty ? nil : String(prevNotes.prefix(4500)),
            recentEvents: previous?.recentTimelineDTOs(for: pin.id, fallbackTitle: previous?.title ?? pin.record.source.appName))
    }

    func mobile(_ action: String, id: UUID, text: String, pin: PinSession, host: AppState) {
        if action == "botStart" {
            guard let profile = remoteProfiles(pin).first(where: { $0.id == id }) else { return }
            start(profile, pins: [pin], host: host, focus: text.isEmpty ? profile.defaultFocus ?? "" : text)
            return
        }
        guard let run = sharedRun(pin.id), run.id == id, run.phoneSyncEnabled, !run.finishing else { return }
        switch action {
        case "botHandle":
            guard let item = run.artifact.pending.first(where: { "wr-" + $0.id.uuidString == text && $0.pinID == pin.id }) else { return }
            handle(record: id, event: item.id)
        case "botPause": run.pause()
        case "botResume" where !run.profile.audio || !run.profile.mic: run.resume()
        case "botFinish": finish(run)
        case "botFocus" where !run.paused: run.changeFocus(text)
        case "botAsk" where !text.isEmpty: run.analyze(text, replace: true)
        default: return
        }
    }
}

private extension BotArtifact {
    var excerpt: String {
        let timeline = events.suffix(8).map(\.line).joined(separator: "\n\n")
        return [String(notes.prefix(4500)), String(timeline.suffix(2200))].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    func recentTimelineDTOs(for pinID: UUID, fallbackTitle: String) -> [CompanionController.OpenUUWatchTimelineDTO] {
        events.filter { $0.severity != "lifecycle" && ($0.pinID == nil || $0.pinID == pinID) }
            .suffix(20)
            .map { item in
                CompanionController.OpenUUWatchTimelineDTO(
                    unread: item.isPending,
                    timestampMs: Int64(item.at.timeIntervalSince1970 * 1000),
                    id: (item.isPending ? "wr-" : "ev-") + item.id.uuidString,
                    kind: "rule",
                    timeText: item.at.formatted(date: .omitted, time: .shortened),
                    headline: item.title ?? fallbackTitle,
                    summary: item.previewText,
                    markdown: item.bodyMarkdown,
                    severity: item.severity ?? "info",
                    imageBase64: nil
                )
            }
    }
}
