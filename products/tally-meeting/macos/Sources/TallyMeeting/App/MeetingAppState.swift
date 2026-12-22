import AppKit
import Foundation
import TallyMeetingCore
import TallySharedUI

public struct PersistedMeetingState: Codable, Sendable, Equatable {
    public var listenConfig: ListenSettingsConfig = ListenSettingsConfig()
    public var stealthEnabled: Bool = true
    public var stealthInScreenShare: Bool {
        get { stealthEnabled }
        set { stealthEnabled = newValue }
    }
    public var appearanceMode: AppAppearanceMode = .system
    public var visualThemePreset: VisualThemePreset = .cloudAzure
    public var appLanguage: AppLanguage = .system
    public var dockPresenceMode: DockPresenceMode = .alwaysInDock
    public var autoDetectMeetingsEnabled: Bool = true
    public var autoStopMeetingAfterSilenceMinutes: Int = 15
    public var calendarSyncEnabled: Bool = false
    public var selectedCalendarIDs: [String] = []
    public var launchAtLogin: Bool = false

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        listenConfig = try c.decodeIfPresent(ListenSettingsConfig.self, forKey: .listenConfig) ?? ListenSettingsConfig()
        stealthEnabled = try c.decodeIfPresent(Bool.self, forKey: .stealthEnabled) ?? true
        appearanceMode = try c.decodeIfPresent(AppAppearanceMode.self, forKey: .appearanceMode) ?? .system
        visualThemePreset = try c.decodeIfPresent(VisualThemePreset.self, forKey: .visualThemePreset) ?? .cloudAzure
        appLanguage = try c.decodeIfPresent(AppLanguage.self, forKey: .appLanguage) ?? .system
        dockPresenceMode = try c.decodeIfPresent(DockPresenceMode.self, forKey: .dockPresenceMode) ?? .alwaysInDock
        autoDetectMeetingsEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoDetectMeetingsEnabled) ?? true
        autoStopMeetingAfterSilenceMinutes = try c.decodeIfPresent(Int.self, forKey: .autoStopMeetingAfterSilenceMinutes) ?? 15
        calendarSyncEnabled = try c.decodeIfPresent(Bool.self, forKey: .calendarSyncEnabled) ?? false
        selectedCalendarIDs = try c.decodeIfPresent([String].self, forKey: .selectedCalendarIDs) ?? []
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
    }
}

public enum MeetingMainSection: String, CaseIterable, Identifiable {
    case meetingAndQA
    case knowledgeAndHistory
    case settings

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .meetingAndQA: return "会议与解答"
        case .knowledgeAndHistory: return "知识与纪要"
        case .settings: return "设置"
        }
    }

    public var symbol: String {
        switch self {
        case .meetingAndQA: return "waveform.and.mic"
        case .knowledgeAndHistory: return "books.vertical"
        case .settings: return "gearshape"
        }
    }
}

public enum MeetingSettingsSection: String, CaseIterable, Identifiable {
    case aiModel
    case voiceAndMeeting
    case generalAndAccount

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .aiModel: return "AI 模型"
        case .voiceAndMeeting: return "语音与会议"
        case .generalAndAccount: return "通用与账号"
        }
    }

    public var symbol: String {
        switch self {
        case .aiModel: return "cpu"
        case .voiceAndMeeting: return "waveform.and.mic"
        case .generalAndAccount: return "person.crop.circle"
        }
    }
}

/// Dedicated state coordinator for standalone `Tally Meeting` (free tier, shared Tally Cloud login, zero host quota usage).
@Observable
@MainActor
public final class MeetingAppState {
    public static let standaloneListenID = UUID(uuidString: "00000000-0000-0000-0000-000000000051")!

    public var persisted: PersistedMeetingState
    public let cloudAccount: CloudAccountManager
    public let permissionManager = MeetingPermissionManager()
    public let localONNXManager = LocalONNXModelManager()
    public let calendarService = CalendarMeetingService()
    public let meetingDetector = MeetingCallDetector()
    public let loginItemManager = LoginItemManager()

    public private(set) var standaloneListenCoordinator: ListenSessionCoordinator?
    public let listenHubStore = ListenHubStore()
    public var selectedMainSection: MeetingMainSection = .meetingAndQA
    public var selectedSettingsSection: MeetingSettingsSection = .aiModel
    public var requestedHubSection: ListenHubSection?

    private let secretStore: KeychainSecretStore
    private let knowledgeStore: LocalKnowledgeFTSStore
    private let reasoningRouter = ReasoningRouter()
    private let ocrService = OCREyedropperService()
    private let storageURL: URL
    private var persistTask: Task<Void, Never>?
    private var listenDrawerPanel: ListenDrawerPanel?
    public var onShowMainWindow: ((MeetingMainSection, MeetingSettingsSection?) -> Void)?

    public var isStealthEnabled: Bool {
        get { persisted.stealthEnabled }
        set {
            persisted.stealthEnabled = newValue
            listenDrawerPanel?.setStealthEnabled(newValue)
            schedulePersist()
        }
    }

    public var isListenActive: Bool {
        standaloneListenCoordinator?.isListening == true
    }

    public var isMeetingSummaryActive: Bool {
        isListenActive && standaloneListenCoordinator?.activeMode.id != "interview"
    }

    public var isLiveQAActive: Bool {
        isListenActive && standaloneListenCoordinator?.activeMode.id == "interview"
    }

    public init() {
        let appDir = LocalEncryptedSecretStore.defaultDirectoryURL(appFolderName: "TallyMeeting")
        try? FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
        self.storageURL = appDir.appendingPathComponent("meeting-state.json")

        let vault = LocalEncryptedSecretStore(
            directoryURL: appDir,
            hkdfSalt: "app.tally.meeting.vault.v1"
        )
        self.secretStore = KeychainSecretStore(service: "app.tally.meeting.secrets", localStore: vault)

        // Shared Tally Cloud login only — strictly disables host registration & relay lease so Free remote slots are never consumed.
        self.cloudAccount = CloudAccountManager(
            secretStore: secretStore,
            enableHostSync: false,
            defaultsKeyPrefix: "tally.meeting.cloud."
        )

        let kbURL = appDir.appendingPathComponent("knowledge.sqlite")
        if let store = try? LocalKnowledgeFTSStore(databaseURL: kbURL) {
            self.knowledgeStore = store
        } else {
            self.knowledgeStore = try! LocalKnowledgeFTSStore(inMemory: true)
        }

        var loaded = Self.loadPersisted(from: storageURL) ?? PersistedMeetingState()
        // Hydrate stored API keys from isolated TallyMeeting secret store
        let activePreset = loaded.listenConfig.aiProviderPresetID
        let savedOpenAI = secretStore.readActiveOpenAISecret(presetID: activePreset)
        if !savedOpenAI.isEmpty && loaded.listenConfig.resolvedOpenAIAPIKey(for: activePreset).isEmpty {
            loaded.listenConfig.setOpenAIAPIKey(savedOpenAI, for: activePreset)
        }
        let savedSTT = secretStore.readSecret(account: KeychainSecretStore.defaultSTTAccount)
        if !savedSTT.isEmpty && loaded.listenConfig.sttAPIKey.isEmpty {
            loaded.listenConfig.sttAPIKey = savedSTT
        }
        self.persisted = loaded

        ThemeManager.shared.appearanceMode = loaded.appearanceMode
        ThemeManager.shared.preset = loaded.visualThemePreset
        L10n.setOverrideLanguage(loaded.appLanguage)

        cloudAccount.startBackgroundLifecycle()
        refreshCalendarConfig()
    }

    public func resolveListenHubCoordinator() -> ListenSessionCoordinator? {
        if let existing = standaloneListenCoordinator {
            return existing
        }
        let coord = ListenSessionCoordinator(
            pinID: Self.standaloneListenID,
            isStandalone: true,
            windowTitle: "Tally Meeting",
            appName: "Tally Meeting",
            bundleID: "com.dingpin.desktop.full",
            frameSnapshotProvider: nil,
            ocrService: ocrService,
            knowledgeStore: knowledgeStore,
            reasoningRouter: reasoningRouter,
            keychainStore: secretStore,
            permissionManager: permissionManager,
            configProvider: { [weak self] in
                self?.persisted.listenConfig ?? ListenSettingsConfig()
            },
            updateListenConfig: { [weak self] mutate in
                guard let self else { return }
                mutate(&self.persisted.listenConfig)
                self.schedulePersist()
            }
        )
        coord.setSilenceAutoStopMinutesProvider { [weak self] in
            self?.persisted.autoStopMeetingAfterSilenceMinutes ?? 15
        }
        standaloneListenCoordinator = coord
        listenHubStore.upsert(
            pinID: Self.standaloneListenID,
            isStandalone: true,
            appName: "Tally Meeting",
            title: "Tally Meeting",
            coordinator: coord
        )
        return coord
    }

    public func toggleDualLineListen(modeID: String) {
        guard let coord = resolveListenHubCoordinator() else { return }
        if coord.isListening && coord.activeMode.id == modeID {
            openActiveListenDrawer()
            return
        }
        persisted.listenConfig.defaultModeId = modeID
        coord.selectMode(persisted.listenConfig.resolvedMode(id: modeID))
        schedulePersist()
        openActiveListenDrawer()
        if !coord.isListening {
            coord.toggleListening()
        }
    }

    public func openActiveListenDrawer() {
        guard let coord = resolveListenHubCoordinator() else { return }
        if let existing = listenDrawerPanel {
            existing.setStealthEnabled(persisted.stealthEnabled)
            existing.setMinimized(false)
            existing.orderFrontRegardless()
            return
        }
        let panel = ListenDrawerPanel(
            hubStore: listenHubStore,
            fallbackCoordinator: coord,
            placement: .topCenter,
            stealthEnabled: persisted.stealthEnabled,
            onOpenHub: { [weak self] section in
                self?.requestedHubSection = section
                self?.onShowMainWindow?(.knowledgeAndHistory, nil)
            },
            onOpenSettings: { [weak self] in
                self?.openSettings(initialSection: .aiModel)
            },
            onOpenPermissionSettings: { [weak self] kind in
                switch kind {
                case "mic": self?.permissionManager.openMicrophonePreferences()
                case "speech": self?.permissionManager.openSpeechRecognitionPreferences()
                case "calendar": self?.permissionManager.openCalendarPreferences()
                default: self?.permissionManager.openScreenRecordingPreferences()
                }
            }
        )
        panel.onCloseRequested = { [weak panel] in
            panel?.orderOut(nil)
        }
        listenDrawerPanel = panel
        panel.orderFrontRegardless()
    }

    public func openSettings(initialSection: MeetingSettingsSection = .aiModel) {
        selectedSettingsSection = initialSection
        onShowMainWindow?(.settings, initialSection)
    }

    public func refreshCalendarConfig() {
        calendarService.configure(
            enabled: persisted.calendarSyncEnabled && permissionManager.hasCalendarAccess(),
            selectedCalendarIdentifiers: persisted.selectedCalendarIDs,
            preAlertMinutes: 5
        )
        meetingDetector.configure(
            enabled: persisted.autoDetectMeetingsEnabled,
            preAlertMinutes: 5,
            calendarService: calendarService,
            isListeningProvider: { [weak self] in
                self?.isListenActive ?? false
            }
        )
    }

    public func isAppleIntelligenceReady() -> Bool {
        reasoningRouter.isAppleIntelligenceAvailable()
    }

    public func testListenConnection() async -> (ok: Bool, message: String) {
        let cfg = persisted.listenConfig
        let key = cfg.resolvedOpenAIAPIKey(for: cfg.aiProviderPresetID)
        return await reasoningRouter.testConnection(config: cfg, apiKey: key)
    }

    public func schedulePersist() {
        persistTask?.cancel()
        persistTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            self?.persistNow()
        }
    }

    public func scheduleQuickPersist() {
        persistTask?.cancel()
        persistTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            self?.persistNow()
        }
    }

    public func persistNow() {
        persistTask?.cancel()
        persistTask = nil
        let cfg = persisted.listenConfig
        let activeKey = cfg.resolvedOpenAIAPIKey(for: cfg.aiProviderPresetID)
        if !activeKey.isEmpty {
            _ = secretStore.saveOpenAISecret(activeKey, presetID: cfg.aiProviderPresetID)
        }
        if !cfg.sttAPIKey.isEmpty {
            _ = secretStore.saveSecret(cfg.sttAPIKey, account: KeychainSecretStore.defaultSTTAccount)
        }
        var sanitized = persisted
        sanitized.listenConfig.openAIAPIKeysByPreset = [:]
        sanitized.listenConfig.sttAPIKey = ""
        if let data = try? JSONEncoder().encode(sanitized) {
            try? data.write(to: storageURL, options: [.atomic])
        }
    }

    public func shutdown() {
        persistNow()
        cloudAccount.stopBackgroundLifecycle()
        standaloneListenCoordinator?.stopListening()
    }

    private static func loadPersisted(from url: URL) -> PersistedMeetingState? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(PersistedMeetingState.self, from: data)
    }
}
