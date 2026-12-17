import Foundation
import Observation
import DingPinCore

@MainActor
public struct ListenHubEntry: Identifiable {
    nonisolated public let pinID: UUID
    nonisolated public var id: UUID { pinID }
    public let isStandalone: Bool
    public var appName: String
    public var title: String
    public let coordinator: ListenSessionCoordinator

    public init(
        pinID: UUID,
        isStandalone: Bool,
        appName: String,
        title: String,
        coordinator: ListenSessionCoordinator
    ) {
        self.pinID = pinID
        self.isStandalone = isStandalone
        self.appName = appName
        self.title = title
        self.coordinator = coordinator
    }
}

/// 全局单中枢听窗管理器：支持多窗口同时保留各自 SCStream 音轨与转录历史，同时确保麦克风全局唯一归属。
@Observable
@MainActor
public final class ListenHubStore {
    public var entries: [ListenHubEntry] = []
    public var activePinID: UUID?
    public var micOwnerPinID: UUID?
    public var isDrawerVisible: Bool = false
    public var isDrawerMinimized: Bool = false
    public var isInlineSettingsOpen: Bool = false

    public init() {}

    public var activeEntry: ListenHubEntry? {
        if let activePinID, let match = entries.first(where: { $0.pinID == activePinID }) {
            return match
        }
        return entries.first
    }

    public var activeListeningCount: Int {
        entries.filter(\.coordinator.isListening).count
    }

    public func entry(for pinID: UUID) -> ListenHubEntry? {
        entries.first(where: { $0.pinID == pinID })
    }

    public func upsert(
        pinID: UUID,
        isStandalone: Bool,
        appName: String,
        title: String,
        coordinator: ListenSessionCoordinator
    ) {
        if let idx = entries.firstIndex(where: { $0.pinID == pinID }) {
            entries[idx].appName = appName
            entries[idx].title = title
        } else {
            entries.append(ListenHubEntry(
                pinID: pinID,
                isStandalone: isStandalone,
                appName: appName,
                title: title,
                coordinator: coordinator
            ))
        }
        if activePinID == nil {
            activePinID = pinID
        }
        if coordinator.micEnabled {
            transferMicrophoneOwnership(to: pinID)
        }
    }

    public func remove(pinID: UUID) {
        entries.removeAll { $0.pinID == pinID }
        if activePinID == pinID {
            activePinID = entries.first?.pinID
        }
        if micOwnerPinID == pinID {
            micOwnerPinID = nil
        }
        if entries.isEmpty {
            isDrawerVisible = false
            isInlineSettingsOpen = false
        }
    }

    public func select(pinID: UUID) {
        guard entries.contains(where: { $0.pinID == pinID }) else { return }
        activePinID = pinID
    }

    /// 排他式麦克风归属转移：确保多应用同时听窗时全局仅一个会话独占本地麦克风。
    public func transferMicrophoneOwnership(to targetPinID: UUID?) {
        guard let targetPinID, entries.contains(where: { $0.pinID == targetPinID }) else {
            for entry in entries where entry.coordinator.micEnabled {
                entry.coordinator.disableMicrophoneImmediately()
            }
            micOwnerPinID = nil
            return
        }

        let ownership = WatchHubCoordinatorLogic.resolveExclusiveMicOwner(
            sessions: entries.map(\.pinID),
            requestedOwner: targetPinID
        )

        for entry in entries where ownership[entry.pinID] != true {
            if entry.coordinator.micEnabled {
                entry.coordinator.disableMicrophoneImmediately()
            }
        }

        micOwnerPinID = targetPinID

        guard let target = entry(for: targetPinID) else {
            return
        }

        Task { @MainActor [weak self] in
            let enabled = await target.coordinator.setMicrophoneEnabled(true)
            if !enabled, self?.micOwnerPinID == targetPinID {
                self?.micOwnerPinID = nil
            }
        }
    }

    public func toggleMicrophone(for pinID: UUID) {
        if micOwnerPinID == pinID, entry(for: pinID)?.coordinator.micEnabled == true {
            transferMicrophoneOwnership(to: nil)
        } else {
            transferMicrophoneOwnership(to: pinID)
        }
    }
}
