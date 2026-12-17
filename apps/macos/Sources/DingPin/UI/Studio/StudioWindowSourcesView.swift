import AppKit
import DingPinCore
import SwiftUI

@MainActor
struct StudioWindowSource: Identifiable {
    let id: UUID
    let title: String
    let appName: String
    let bundleID: String
    let session: PinSession?
    let coordinator: ListenSessionCoordinator?

    var agentSource: AgentWindowSource {
        AgentWindowSource(
            pinID: id,
            title: title,
            appName: appName,
            bundleID: bundleID,
            captureController: session?.record.watchConfig.aiVision.isEnabled == true ? session?.controller : nil,
            cachedOCR: "",
            listenCoordinator: coordinator?.isListening == true ? coordinator : nil
        )
    }
}

extension AppState {
    var studioSources: [StudioWindowSource] {
        var sources = sessions.map { session in
            StudioWindowSource(
                id: session.id,
                title: studioWindowTitle(for: session),
                appName: session.record.source.appName,
                bundleID: session.record.source.bundleID,
                session: session,
                coordinator: session.listenCoordinator ?? listenHubStore.entry(for: session.id)?.coordinator
            )
        }
        if let standaloneListenCoordinator,
           !sources.contains(where: { $0.id == standaloneListenCoordinator.pinID }) {
            sources.append(StudioWindowSource(
                id: standaloneListenCoordinator.pinID,
                title: standaloneListenCoordinator.windowTitle,
                appName: "独立听会",
                bundleID: standaloneListenCoordinator.bundleID,
                session: nil,
                coordinator: standaloneListenCoordinator
            ))
        }
        return sources
    }

    func selectStudioSource(_ pinID: UUID, open: Bool = false, syncPanel: Bool = true) {
        guard let source = studioSources.first(where: { $0.id == pinID }) else { return }
        if syncPanel, let session = source.session { showStudioWindow(session) }
        studioDrawerState.activePinID = pinID
        watchHubStore.selectedScope = .pin(pinID)
        listenHubStore.select(pinID: pinID)
        clotheslineController.setStudioSelection(pinID, references: [])
        if open {
            openStudioChatTab(for: pinID)
        }
    }
}
