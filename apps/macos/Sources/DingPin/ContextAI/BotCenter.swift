import AppKit
import DingPinCore
import Foundation
import os

private final class BotOCRQueue: @unchecked Sendable {
    static let shared = BotOCRQueue()
    private let queue = DispatchQueue(label: "app.tally.bot.ocr", qos: .utility)

    func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try Task.checkCancellation()
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    if cancelled.withLock({ $0 }) {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    do {
                        let result = try autoreleasepool {
                            try work()
                        }
                        continuation.resume(returning: result)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }
}

@MainActor @Observable final class BotCenter {
    static let root = CoalescedStore<PersistedAppState>.defaultStateFileURL().deletingLastPathComponent().appendingPathComponent("Bots")
    private let profilesFile = root.appendingPathComponent("profiles.json")
    @ObservationIgnored private var loadRecordsTask: Task<Void, Never>?
    weak var host: AppState?
    var profiles: [BotProfile] = []
    var quick = BotQuickAccess()
    var showLibrary = false
    var showInbox = false
    var composing = false
    var project = ""
    var projects: [String] = []
    enum Removal {
        case project(String), conversation(UUID)
    }
    var removal: Removal?
    var composeText = ""
    var askOnly = false
    var initialSelection: Set<UUID> = []
    var quickDraft = false
    var suggestedWindows: [WindowIdentity] = []
    let dialogue = BotDialogue()
    // Coalesce concurrent Vision requests only for the same sample and crop.
    // Each run still owns its transition history and privacy decision.
    private struct SampleKey: Hashable {
        let pin: UUID
        let sequence: UInt64, previous: UInt64?
        let area: CGRect
        let rows, image, allowMinorJitterSkip, skipTopChrome: Bool
    }
    @ObservationIgnored private var reads: [SampleKey: Task<BotFrame?, Error>] = [:]
    func readFrame(
        _ frame: SendablePixelBuffer,
        sequence: UInt64,
        pin: UUID,
        profile: BotProfile,
        previous: UInt64?,
        manual: Bool,
        previousGrid: [UInt8]? = nil,
        previousDots: [CGPoint]? = nil,
        allowMinorJitterSkip: Bool = false,
        skipTopChromeFraction: CGFloat = 0
    ) async throws -> BotFrame? {
        let key = SampleKey(
            pin: pin,
            sequence: sequence,
            previous: previous,
            area: profile.area,
            rows: profile.supports("sessionRows"),
            image: manual || !profile.local || profile.pictures,
            allowMinorJitterSkip: allowMinorJitterSkip,
            skipTopChrome: skipTopChromeFraction > 0
        )
        if let reading = reads[key] { return try await reading.value }
        let reading = Task.detached(priority: .utility) {
            try await BotOCRQueue.shared.run {
                try BotFrame.read(
                    frame.buffer,
                    profile: profile,
                    previous: previous,
                    manual: manual,
                    previousGrid: previousGrid,
                    previousDots: previousDots,
                    allowMinorJitterSkip: allowMinorJitterSkip,
                    skipTopChromeFraction: skipTopChromeFraction
                )
            }
        }
        reads[key] = reading
        defer { reads[key] = nil }
        return try await reading.value
    }
    var records: [BotArtifact] = []
    var runs: [BotRun] = []
    var message = ""
    var watching: Int { runs.filter { !$0.paused && $0.profile.screen }.reduce(0) { $0 + $1.targets.count - $1.missingPins.count } }
    var listening: Int { runs.filter { !$0.paused && $0.profile.audio }.count }
    func pauseAll(_ reason: String) { for run in runs where !run.paused { run.pause(reason) } }
    var selectedID: UUID?
    var eventID: UUID?
    var draft: BotProfile?
    var initialPin: UUID?
    var draftFocus = ""
    var composition: BotProfile?
    var sourceWindows: [WindowIdentity] = []
    var choosingWindows = false
    var continueAfterPicking = false
    var confirmSnapshot = false
    var showDetails = false
    var editingRecipe = false
    var forceNewSessionDraft = false
    var resumingRecordID: UUID?
    func closePanels() {
        confirmSnapshot = false; showInbox = false; showDetails = false; choosingWindows = false; showLibrary = false
        if draft != nil { draft = nil; suggestedWindows = []; releaseUnused() }
        editingRecipe = false; forceNewSessionDraft = false; resumingRecordID = nil
    }
    func showReminders() {
        closePanels(); showInbox = true; host?.openMainHome()
    }
    func compose(template: String) {
        guard let item = BotTemplate.catalog.first(where: { $0.id == template }) else { return }
        compose(BotProfile(item)); host?.openMainHome()
    }
    func compose(_ profile: BotProfile) {
        let isNew = composing || selectedID == nil
        let previous = composition
        if !isNew { newConversation() } else { closePanels(); composing = true; askOnly = false }
        composition = profile
        if composeText.isEmpty || composeText == previous?.defaultFocus || composeText == previous?.purpose {
            composeText = [profile.defaultFocus, profile.purpose].compactMap { $0 }.first { !$0.isEmpty } ?? ""
        }
    }
    var temporary = Set<UUID>()
    var unread: [ObservationEvent] {
        (runs.flatMap { $0.artifact.pending } + records.flatMap(\.pending)).sorted { $0.at > $1.at }
    }
    var missingCount: Int { runs.reduce(0) { $0 + $1.missingPins.count } }
    var activeCount: Int { runs.filter { !$0.paused }.count }
    func canVisit(_ event: ObservationEvent) -> Bool {
        guard let pin = event.pinID, let run = current(pin, event: event.id),
              run.artifact.alertForVisit(pin: pin, event: event.id) != nil,
              let session = host?.sessions.first(where: { $0.id == pin }) else { return false }
        return run.canOpen(session)
    }
    func visit(_ event: ObservationEvent) {
        guard let file = conversations.first(where: { record in record.pending.contains { $0.id == event.id } }) else { return }
        guard canVisit(event), let pin = event.pinID, let host else {
            open(file.id, event: event.id)
            message = "原窗口不可用，已打开当时的记录。"; return
        }
        host.locateSource(for: pin, eventID: event.id)
    }
    func visitSingleAlert() -> Bool {
        guard pendingCount == 1, let event = unread.first else { return false }
        visit(event); return true
    }
    var pendingCount: Int { runs.reduce(0) { $0 + $1.artifact.pending.count } + records.reduce(0) { $0 + $1.pending.count } }
    var readout: String {
        if pendingCount > 0 { return "\(pendingCount) 条新提醒" }
        if missingCount > 0 { return "\(missingCount) 窗看不到" }
        if activeCount > 0 { return "正在看 \(activeCount) 件" }
        return runs.isEmpty ? "Tally" : "已暂停"
    }
    func open(_ id: UUID? = nil, event: UUID? = nil) {
        closePanels(); composing = false; message = ""
        let target = event ?? (id == nil ? unread.first?.id : nil)
        if let target {
            selectedID = id ?? (runs.map(\.artifact) + records).first { $0.events.contains { $0.id == target } }?.id
        } else { selectedID = id ?? runs.first?.id ?? records.first?.id }
        eventID = target
        host?.openMainHome(section: .bots)
    }
    func openPending(for pin: UUID) -> Bool {
        guard let item = unread.first(where: { $0.pinID == pin }) else { return false }
        open(event: item.id); return true
    }
    func edit(_ profile: BotProfile, pin: UUID? = nil, focus: String = "", pins: Set<UUID> = [], quick: Bool = false) {
        if !quick && !composing { project = conversations.first { $0.id == selectedID }?.project ?? "" }
        showLibrary = false; showInbox = false; choosingWindows = false; showDetails = false
        suggestedWindows = []; initialSelection = pins; quickDraft = quick
        initialPin = pin; draftFocus = focus; message = ""; draft = profile
    }
    func present(_ pin: PinSession) {
        if let run = current(pin.id) {
            if run.missingPins.contains(pin.id) || !openPending(for: pin.id) { open(run.id) }
            return
        }
        guard host != nil else { return }
        if pin.record.watchConfig.hasAnyActiveRule || pin.listenCoordinator?.isListening == true {
            showReminders(); return
        }
        open()
        guard pin.botSelectable else {
            message = "此窗口暂不可关注，请检查来源与隐私设置。"; releaseUnused(); return
        }
        let key = BotTemplate.scenes(bundle: pin.record.source.bundleID, name: pin.record.source.appName).first ?? BotTemplate.recommend(pin.record.source.appName)
        guard let item = BotTemplate.catalog.first(where: { $0.id == key }) else {
            message = "未能加载 Bot，请检查应用资源。"; releaseUnused(); return
        }
        edit(BotProfile(item), pin: pin.id)
    }
    func releaseUnused() {
        for id in temporary where current(id) == nil && !quick.startingPins.contains(id) {
            temporary.remove(id)
            if let pin = host?.sessions.first(where: { $0.id == id }), pin.record.backgroundAppWindow,
               !pin.record.watchConfig.hasAnyActiveRule, pin.listenCoordinator?.isListening != true { host?.closePin(id) }
        }
    }
    var sharedRecords: [UUID: (profile: UUID, record: UUID)] = [:]
    func newConversation(in group: String = "") {
        closePanels(); composition = nil; sourceWindows = []
        dialogue.clearNewTurn()
        selectedID = nil; eventID = nil; composing = true
        forceNewSessionDraft = false; resumingRecordID = nil
        project = group; composeText = ""; message = ""; askOnly = false
    }
    init() {
        projects = UserDefaults.standard.stringArray(forKey: "tally.projects") ?? []
        if let data = try? Data(contentsOf: profilesFile) {
            do { profiles = try JSONDecoder().decode([BotProfile].self, from: data) }
            catch { message = "助手配置无法读取：" + error.localizedDescription }
        }
        let rootDir = Self.root
        loadRecordsTask = Task.detached(priority: .utility) { [weak self] in
            let children = (try? FileManager.default.contentsOfDirectory(at: rootDir, includingPropertiesForKeys: nil)) ?? []
            let loaded = children.compactMap { url -> BotArtifact? in
                guard UUID(uuidString: url.lastPathComponent) != nil,
                      let data = try? Data(contentsOf: url.appendingPathComponent("record.json")) else { return nil }
                return try? JSONDecoder().decode(BotArtifact.self, from: data)
            }.sorted { $0.started > $1.started }
            await MainActor.run { [weak self] in
                guard let self else { return }
                let existing = Set(self.records.map(\.id)).union(self.runs.map(\.id))
                let fresh = loaded.filter { !existing.contains($0.id) }
                if !fresh.isEmpty {
                    self.records = (self.records + fresh).sorted { $0.started > $1.started }
                }
            }
        }
    }
    func handle(record: UUID, event: UUID, done: Bool = true) {
        if let run = runs.first(where: { $0.id == record }) {
            guard run.artifact.handle(event, done: done) else { return }
            run.persist(immediate: true)
        } else if let index = records.firstIndex(where: { $0.id == record }) {
            var file = records[index]
            guard file.handle(event, done: done) else { return }
            BotDiskWriter.shared.schedule(file, folder: file.folder, immediate: true)
            records[index] = file
        } else { return }
        if done, let host {
            MacSystemNotificationNotifier.shared.dismissBotAlerts([event])
            for pin in host.watchHubStore.entries { host.watchHubStore.markRead(pinID: pin.id, entryID: "wr-" + event.uuidString) }
        }
        if selectedID == record && (!done || eventID == event) { eventID = done ? nil : event }
        syncAlerts()
    }
    func updateInbox(_ ids: Set<UUID>, record: UUID? = nil, clearViewed: Bool = false) {
        guard !ids.isEmpty else { return }
        var updated = Set<UUID>()
        for var file in conversations where record == nil || file.id == record {
            let changed = clearViewed ? file.clearViewed(ids) : file.markViewed(ids)
            guard !changed.isEmpty else { continue }
            BotDiskWriter.shared.schedule(file, folder: file.folder, immediate: true)
            if let run = runs.first(where: { $0.id == file.id }) { run.artifact = file }
            else if let index = records.firstIndex(where: { $0.id == file.id }) { records[index] = file }
            updated.formUnion(changed)
        }
        guard !updated.isEmpty else { return }
        if let selected = eventID, updated.contains(selected) { eventID = nil }
        let keys = Set(updated.map { "wr-" + $0.uuidString })
        if clearViewed { host?.watchHubStore.forgetBotAlerts(ids: keys) }
        else { host?.watchHubStore.markBotAlertsRead(keys) }
        MacSystemNotificationNotifier.shared.dismissBotAlerts(updated)
        syncAlerts()
    }
    private func syncAlerts() {
        host?.refreshSpatialHUDs()
        host?.syncWatchUnreadBadgesToPanels()
        host?.companionController?.pushPinsUpdate(force: true)
    }
    func save(_ profile: BotProfile, delete: Bool = false) {
        message = ""
        var updated = profiles.filter { $0.id != profile.id }
        if !delete { updated.insert(profile, at: 0) }
        do {
            try FileManager.default.createDirectory(at: Self.root, withIntermediateDirectories: true)
            try JSONEncoder().encode(updated).write(to: profilesFile, options: .atomic)
            profiles = updated
            quick.forget(profile: profile.id)
            for run in runs where run.profile.id == profile.id && (delete || !profile.apps.contains(run.bundle)) {
                run.pause("配置已更改"); archive(run, share: false)
            }
            sharedRecords = sharedRecords.filter { $0.value.profile != profile.id }
            host?.watchHubStore.forgetBotAlerts(profile: profile.id)
            syncAlerts()
        } catch { message = error.localizedDescription }
    }
    func deleteConversation(_ id: UUID) {
        guard let record = conversations.first(where: { $0.id == id }) else { return }
        dialogue.forget(id)
        BotDiskWriter.shared.cancel(id: id)
        if let run = runs.first(where: { $0.id == id }) {
            run.discard()
            BotCuePanel.shared.dismiss(id)
            runs.removeAll { $0.id == id }
            if draft == nil { releaseUnused() }
        }
        do {
            if FileManager.default.fileExists(atPath: record.folder.path) { try FileManager.default.removeItem(at: record.folder) }
            records.removeAll { $0.id == id }
            sharedRecords = sharedRecords.filter { $0.value.record != id }
            if selectedID == id {
                selectedID = nil; eventID = nil; showDetails = false
                if draft == nil && !composing { newConversation() }
            }
            host?.watchHubStore.forgetBotAlerts(ids: Set(record.events.map { "wr-" + $0.id.uuidString }))
        } catch {
            if !records.contains(where: { $0.id == id }) { records.insert(record, at: 0) }
            message = "删除对话失败：" + error.localizedDescription
        }
        syncAlerts()
    }
    func watching(_ pin: UUID) -> [BotRun] { runs.filter { $0.targets[pin] != nil } }
    func current(_ pin: UUID, event: UUID? = nil) -> BotRun? {
        let tasks = watching(pin)
        if let event { return tasks.first { $0.artifact.alertForVisit(pin: pin, event: event) != nil } }
        return tasks.first { $0.id == selectedID } ?? tasks.first { !$0.paused } ?? tasks.first
    }
    func sharedRun(_ pin: UUID) -> BotRun? {
        let synced = watching(pin).filter(\.phoneSyncEnabled)
        return synced.first { $0.id == selectedID } ?? synced.first { !$0.paused } ?? synced.first
    }
    func refreshCapture(_ pin: PinSession) {
        let active = watching(pin.id).filter { !$0.paused && $0.profile.screen && !$0.missingPins.contains(pin.id) }
        pin.controller.setBotResolution(active.map { $0.profile.supports("sessionRows") ? 1600 : 1280 }.max() ?? 0)
    }
    func interrupt(_ pin: UUID) {
        for run in watching(pin) where !run.finishing { run.lose(pin) }
    }
    func stopAll() {
        quick.cancel(); dialogue.stop(); BotCuePanel.shared.dismiss(); BotQuickPanel.shared.close()
        for run in runs { run.pause(); archive(run, share: false) }
        BotDiskWriter.shared.flushSync()
    }
    func finish(_ run: BotRun, summarize: Bool = true) {
        guard !run.finishing else { return }
        run.finishing = true; BotCuePanel.shared.dismiss(run.id)
        let mic = run.listener
        run.pause("正在整理")
        if let mic, mic.isFinishing, summarize {
            mic.onBotAudioDrained = { [weak self, weak run] in
                guard let self, let run, self.runs.contains(where: { $0 === run }) else { return }
                self.complete(run, summarize: true)
            }
        } else { complete(run, summarize: summarize) }
    }
    private func complete(_ run: BotRun, summarize: Bool) {
        guard runs.contains(where: { $0 === run }) else { return }
        if summarize && run.profile.needsNotes && !run.profile.local && !run.artifact.events.isEmpty {
            let instruction = run.profile.mode == "realtime"
                ? "按时间整理问题和复习要点，优先列出我标记的问题。助手建议不是我的回答。" + (run.profile.mic ? "只引用有麦克风原话的回答。" : "没有录制我的回答，不能评价我答得如何。")
                : "整理本轮最终文档，保留时间与未确认事项。"
            run.analyze(instruction, final: true)
        } else { archive(run) }
    }
    func archive(_ run: BotRun, share: Bool = true) {
        guard runs.contains(where: { $0 === run }) else { return }
        if share && run.phoneSyncEnabled {
            for pin in run.targets.keys { sharedRecords[pin] = (run.profile.id, run.id) }
        }
        run.persist(immediate: true)
        BotCuePanel.shared.dismiss(run.id)
        if run.artifact.hasContent || FileManager.default.fileExists(atPath: run.artifact.folder.appendingPathComponent("record.json").path) { records.insert(run.artifact, at: 0) }
        else if selectedID == run.id { selectedID = nil; eventID = nil }
        runs.removeAll { $0.id == run.id }
        if draft == nil { releaseUnused() }
        host?.refreshSpatialHUDs()
        run.host?.companionController?.pushPinsUpdate(force: true)
    }
    func stopPersistent(_ run: BotRun) {
        guard runs.contains(where: { $0 === run }), !run.finishing else { return }
        let keepID = run.id
        run.pause("已停止")
        archive(run, share: true)
        if records.contains(where: { $0.id == keepID }) {
            selectedID = keepID
            eventID = nil
        }
    }

    func markArchived(_ fileID: UUID) {
        if let run = runs.first(where: { $0.id == fileID }) {
            run.artifact.archived = true
            run.pause("已归档")
            archive(run, share: false)
        } else if let idx = records.firstIndex(where: { $0.id == fileID }) {
            records[idx].archived = true
            BotDiskWriter.shared.schedule(records[idx], folder: records[idx].folder, immediate: true)
            syncAlerts()
        }
    }

    func archiveAndStartNew(_ file: BotArtifact, host: AppState) {
        markArchived(file.id)
        if let bundle = file.effectiveBundleID, let templateID = file.recipe?.templateID {
            let item = BotQuickItem(bundle: bundle, name: file.app, templateID: templateID)
            quick.launch(item, host: host, edit: true, newTask: true, focus: file.focus ?? "", project: file.project ?? "")
        } else {
            newConversation(in: file.project ?? "")
        }
    }

    func resumeDormant(_ file: BotArtifact, host: AppState) {
        if let run = runs.first(where: { $0.id == file.id }) {
            if run.paused && run.missingPins.isEmpty {
                run.resume()
                open(run.id, event: run.artifact.pending.last?.id)
                return
            }
        }
        guard let bundle = file.effectiveBundleID, let templateID = file.recipe?.templateID else {
            message = "该历史记录缺少原始应用信息，请从「新对话」重新开启。"
            return
        }
        resumingRecordID = file.id
        forceNewSessionDraft = false
        let item = BotQuickItem(bundle: bundle, name: file.app, templateID: templateID)
        quick.launch(
            item,
            host: host,
            edit: false,
            newTask: false,
            focus: file.focus ?? "",
            project: file.project ?? "",
            targetRecordID: file.id,
            overrideProfile: file.recipe
        )
    }

    @discardableResult
    func start(
        _ profile: BotProfile,
        pins: [PinSession],
        host: AppState,
        focus: String,
        project: String = "",
        reuseExisting: Bool = true,
        targetRecordID: UUID? = nil
    ) -> BotRun? {
        message = ""
        guard let pin = pins.first, Set(pins.map(\.id)).count == pins.count, profile.ready, !profile.apps.isEmpty,
              profile.apps.contains(pin.record.source.bundleID), pins.allSatisfy({
                  $0.botEligible && $0.captureState.isHealthyStreaming && $0.record.source.bundleID == pin.record.source.bundleID && !$0.record.watchConfig.hasAnyActiveRule && $0.listenCoordinator?.isListening != true && $0.listenCoordinator?.isStarting != true
              }) else { message = "请选择同一应用中正在出画的窗口。"; return nil }

        let allowReuse = profile.isPersistent && reuseExisting
        let bundle = pin.record.source.bundleID
        let appLabel = bundle.lowercased() == "com.openai.codex" ? "Codex" : pin.record.source.appName
        let purpose = profile.template?.purpose ?? ""

        let matchedRun: BotRun? = allowReuse ? (
            targetRecordID.flatMap { targetID in runs.first { $0.id == targetID && !$0.finishing } }
            ?? runs.first {
                !$0.finishing && $0.artifact.canReuseForWatch(
                    bundleID: bundle,
                    appName: appLabel,
                    templateID: profile.templateID,
                    focus: focus,
                    project: project,
                    templatePurpose: purpose
                )
            }
        ) : nil

        if profile.audio && (host.sessions.contains { $0.record.source.bundleID == pin.record.source.bundleID && ($0.listenCoordinator?.isListening == true || $0.listenCoordinator?.isStarting == true) } || runs.contains { $0.id != matchedRun?.id && $0.bundle == pin.record.source.bundleID && $0.profile.audio }) {
            message = "其他任务正在使用这个应用的声音，请先结束原任务。"; return nil
        }
        if profile.audio && (host.knowledgeStore == nil || pin.controller.currentTargetPID() == nil || (profile.local && host.persisted.listenConfig.sttEngine == .openAICompatibleSTT)) {
            message = "无法接入音源，请检查窗口及本机语音识别配置。"; return nil
        }
        if BotTemplate.isBrowser(bundle: pin.record.source.bundleID, name: pin.record.source.appName),
           !pins.allSatisfy({ WindowDiscovery.matchesTitle($0.record.source.windowTitle, window: $0.record.source.windowID!, pid: $0.controller.currentTargetPID()) }) {
            message = "浏览器页面已变化或无法核对标题，请重新选择。"; return nil
        }

        if let existingRun = matchedRun {
            if existingRun.paused || !existingRun.missingPins.isEmpty || Set(existingRun.targets.keys) != Set(pins.map(\.id)) {
                existingRun.rebind(profile: profile, pins: pins, focus: focus)
                existingRun.resume()
            }
            if draft != nil {
                composition = nil; sourceWindows = []; selectedID = existingRun.id; eventID = existingRun.artifact.pending.last?.id
                composing = false; showInbox = false; composeText = ""; forceNewSessionDraft = false; resumingRecordID = nil
            }
            return existingRun
        }

        var resumingArtifact: BotArtifact?
        if allowReuse {
            let dormantIndex: Int?
            if let targetRecordID {
                dormantIndex = records.firstIndex { $0.id == targetRecordID && !$0.isExplicitlyArchived }
            } else {
                dormantIndex = records.indices
                    .filter {
                        records[$0].canReuseForWatch(
                            bundleID: bundle,
                            appName: appLabel,
                            templateID: profile.templateID,
                            focus: focus,
                            project: project,
                            templatePurpose: purpose
                        )
                    }
                    .max { BotConversationGrouping.latestActivity(for: records[$0]) < BotConversationGrouping.latestActivity(for: records[$1]) }
            }
            if let dormantIndex {
                resumingArtifact = records.remove(at: dormantIndex)
            }
        }

        let run = BotRun(profile, pins: pins, host: host, focus: focus, resuming: resumingArtifact)
        if !project.isEmpty {
            run.artifact.project = project
        }
        runs.append(run); run.resume(); run.persist(immediate: true)
        if profile.mode == "realtime", !run.paused { run.showCue() }
        if draft != nil {
            composition = nil; sourceWindows = []; selectedID = run.id; eventID = run.artifact.pending.last?.id
            composing = false; showInbox = false; composeText = ""; forceNewSessionDraft = false; resumingRecordID = nil
        }
        return run
    }
}

extension PinSession {
    var botEligible: Bool { botSelectable && controller.currentTargetPID() != nil }
    var botSelectable: Bool {
        let source = record.source
        guard source.kind == .window, source.windowID != nil, !source.bundleID.isEmpty, controller.hasWindowSource,
              !record.privacyMask.isEnabled, !isFrozen else { return false }
        return Self.supportsBot(bundle: source.bundleID, app: source.appName, title: source.windowTitle)
    }
    nonisolated static func supportsBot(bundle: String, app: String, title: String) -> Bool {
        !bundle.isEmpty && !RemoteRunningAppFilter.isAppHelper(bundle) && !SensitivePrivacyGuard.isSensitiveWindow(bundleID: bundle, appName: app, windowTitle: title)
    }
}

extension BotArtifact {
    @MainActor var folder: URL { BotCenter.root.appendingPathComponent(id.uuidString) }
    @MainActor func export() throws {
        let picker = NSOpenPanel(); picker.canChooseDirectories = true; picker.canChooseFiles = false
        picker.canCreateDirectories = true; picker.prompt = exportTitle
        guard picker.runModal() == .OK, let url = picker.url else { return }
        let destination = url.appendingPathComponent("Tally-" + id.uuidString)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        for image in Set(events.compactMap(\.image)) where image == URL(fileURLWithPath: image).lastPathComponent && image.hasSuffix(".jpg") {
            try FileManager.default.copyItem(at: folder.appendingPathComponent(image), to: destination.appendingPathComponent(image))
        }
        try markdown.write(to: destination.appendingPathComponent("Tally.md"), atomically: true, encoding: .utf8)
        NSWorkspace.shared.activateFileViewerSelecting([destination])
    }
}

/// Serial background writer coalescing frequent `record.json` and JPEG writes off `@MainActor`.
final class BotDiskWriter: @unchecked Sendable {
    static let shared = BotDiskWriter()

    private let queue = DispatchQueue(label: "app.tally.bot.io", qos: .utility)
    private let lock = NSLock()
    private var pendingArtifacts: [UUID: (artifact: BotArtifact, folder: URL, workItem: DispatchWorkItem)] = [:]

    private init() {}

    func schedule(_ artifact: BotArtifact, folder: URL, immediate: Bool = false) {
        let id = artifact.id
        let item = DispatchWorkItem { [weak self] in
            self?.lock.withLock {
                _ = self?.pendingArtifacts.removeValue(forKey: id)
            }
            Self.writeArtifact(artifact, to: folder)
        }
        lock.withLock {
            pendingArtifacts[id]?.workItem.cancel()
            pendingArtifacts[id] = (artifact, folder, item)
        }
        if immediate {
            queue.async(execute: item)
        } else {
            queue.asyncAfter(deadline: .now() + 0.4, execute: item)
        }
    }

    func writeImage(_ data: Data, to fileURL: URL) {
        queue.async {
            do {
                try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: fileURL, options: .atomic)
            } catch {}
        }
    }

    func cancel(id: UUID) {
        lock.withLock {
            pendingArtifacts.removeValue(forKey: id)?.workItem.cancel()
        }
        queue.sync {}
    }

    func flushSync() {
        let remaining = lock.withLock { () -> [(BotArtifact, URL)] in
            let list = pendingArtifacts.values.map { item -> (BotArtifact, URL) in
                item.workItem.cancel()
                return (item.artifact, item.folder)
            }
            pendingArtifacts.removeAll()
            return list
        }
        queue.sync {
            for (artifact, folder) in remaining {
                Self.writeArtifact(artifact, to: folder)
            }
        }
    }

    private static func writeArtifact(_ artifact: BotArtifact, to folder: URL) {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(artifact).write(to: folder.appendingPathComponent("record.json"), options: .atomic)
        } catch {}
    }
}
