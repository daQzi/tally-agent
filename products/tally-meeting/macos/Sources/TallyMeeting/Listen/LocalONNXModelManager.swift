import AppKit
import CryptoKit
import TallyMeetingCore
import TallySharedUI
import Foundation

private final class ArchiveDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private let destinationURL: URL
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private var didResume = false

    init(
        destinationURL: URL,
        continuation: CheckedContinuation<URL, Error>,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) {
        self.destinationURL = destinationURL
        self.continuation = continuation
        self.onProgress = onProgress
        super.init()
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        onProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let statusCode = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        if statusCode >= 400 {
            completeOnce(.failure(NSError(
                domain: "app.tally.onnx-download",
                code: statusCode,
                userInfo: [NSLocalizedDescriptionKey: "下载返回 HTTP \(statusCode)，请检查网络或切换镜像前缀"]
            )))
            return
        }

        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: destinationURL.path) {
                try fm.removeItem(at: destinationURL)
            }
            try fm.moveItem(at: location, to: destinationURL)
            completeOnce(.success(destinationURL))
        } catch {
            completeOnce(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            completeOnce(.failure(error))
        }
    }

    private func completeOnce(_ result: Result<URL, Error>) {
        let cont = lock.withLock { () -> CheckedContinuation<URL, Error>? in
            guard !didResume else { return nil }
            didResume = true
            let c = continuation
            continuation = nil
            return c
        }
        cont?.resume(with: result)
    }
}

/// 类似 T3code / Orca Agent 工具链管理器：
/// 在不增加 DingPin 主安装包体积的前提下，于设置页按需下载、解包、校验与测试 `sherpa-onnx` 与开源 ONNX 语音大模型。
@Observable
@MainActor
public final class LocalONNXModelManager {
    public var isRuntimeInstalled: Bool = false
    public var isSpeakerModelInstalled: Bool = false
    public var speakerModelDiskSize: String?
    public var installedModelIDs: Set<String> = []
    public var outdatedModelIDs: Set<String> = []
    public var modelDiskSizes: [String: String] = [:]

    public var activeModelDownloadID: String?
    public var activeStageTitle: String?
    public var downloadProgress: Double = 0
    public var downloadDetailText: String?
    public var isBusy: Bool = false
    public var isTesting: Bool = false
    public var feedbackMessage: String?
    public var errorMessage: String?

    private var activeTask: Task<Void, Never>?
    private var activeDownloadTask: URLSessionDownloadTask?
    private var activeSession: URLSession?

    public init() {
        refreshInventory()
    }

    // MARK: - Static Disk Resolution (Zero MainActor Hop Required for Speech Service)

    nonisolated public static func baseDirectoryURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("Tally", isDirectory: true)
            .appendingPathComponent("LocalONNX", isDirectory: true)
    }

    nonisolated public static func runtimeDirectoryURL() -> URL {
        baseDirectoryURL()
            .appendingPathComponent("runtime", isDirectory: true)
            .appendingPathComponent("sherpa-onnx-\(LocalONNXModelCatalog.runtimeVersion)", isDirectory: true)
    }

    nonisolated public static func modelDirectoryURL(id: String) -> URL {
        baseDirectoryURL()
            .appendingPathComponent("models", isDirectory: true)
            .appendingPathComponent(id, isDirectory: true)
    }

    nonisolated public static func speakerDirectoryURL() -> URL {
        baseDirectoryURL().appendingPathComponent("speaker", isDirectory: true)
    }

    nonisolated public static func speakerModelFileURL() -> URL {
        speakerDirectoryURL().appendingPathComponent(LocalONNXModelCatalog.speakerEmbeddingPreset.fileName)
    }

    nonisolated public static func isSpeakerModelInstalled() -> Bool {
        let url = speakerModelFileURL()
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else {
            return false
        }
        return size.int64Value == 28_281_139
    }

    nonisolated public static func resolveRuntimePaths(in customRoot: URL? = nil) -> (serverBinary: URL, libDirectory: URL)? {
        let root = customRoot ?? runtimeDirectoryURL()
        guard let serverBinary = findFile(named: "sherpa-onnx-offline-websocket-server", under: root, maxDepth: 4) else {
            return nil
        }
        let binParent = serverBinary.deletingLastPathComponent().deletingLastPathComponent()
        let siblingLib = binParent.appendingPathComponent("lib", isDirectory: true)
        if FileManager.default.fileExists(atPath: siblingLib.path) {
            return (serverBinary, siblingLib)
        }
        return (serverBinary, serverBinary.deletingLastPathComponent())
    }

    nonisolated public static func resolveLaunchBundle(modelID: String) -> LocalONNXLaunchBundle? {
        guard let runtime = resolveRuntimePaths() else { return nil }
        let preset = LocalONNXModelCatalog.preset(id: modelID)
        let modelDir = modelDirectoryURL(id: preset.id)
        guard let files = LocalONNXModelCatalog.discoverModelFiles(
            in: modelDir,
            architecture: preset.architecture,
            preferInt8: preset.preferInt8
        ) else {
            return nil
        }
        return LocalONNXLaunchBundle(
            preset: preset,
            serverBinary: runtime.serverBinary,
            libDirectory: runtime.libDirectory,
            modelFiles: files
        )
    }

    nonisolated public static func isModelReady(modelID: String) -> Bool {
        resolveLaunchBundle(modelID: modelID) != nil
    }

    // MARK: - Inventory & File Management

    public func refreshInventory() {
        isRuntimeInstalled = Self.resolveRuntimePaths() != nil
        isSpeakerModelInstalled = Self.isSpeakerModelInstalled()
        if isSpeakerModelInstalled,
           let attrs = try? FileManager.default.attributesOfItem(atPath: Self.speakerModelFileURL().path),
           let size = attrs[.size] as? NSNumber,
           size.int64Value > 0 {
            speakerModelDiskSize = ByteCountFormatter.string(fromByteCount: size.int64Value, countStyle: .file)
        } else {
            speakerModelDiskSize = nil
        }

        var installed: Set<String> = []
        var outdated: Set<String> = []
        var sizes: [String: String] = [:]
        for preset in LocalONNXModelCatalog.presets {
            let dir = Self.modelDirectoryURL(id: preset.id)
            if LocalONNXModelCatalog.discoverModelFiles(
                in: dir,
                architecture: preset.architecture,
                preferInt8: preset.preferInt8
            ) != nil {
                installed.insert(preset.id)
                if preset.id == "sensevoice-small-int8",
                   LocalONNXModelCatalog.isLegacyYueSenseVoiceDirectory(dir) {
                    outdated.insert(preset.id)
                }
                let bytes = Self.directorySize(at: dir)
                if bytes > 0 {
                    sizes[preset.id] = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
                }
            }
        }
        installedModelIDs = installed
        outdatedModelIDs = outdated
        modelDiskSizes = sizes
    }

    private func ensureBaseDirectoryExcludedFromBackup() throws {
        var baseURL = Self.baseDirectoryURL()
        try FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try? baseURL.setResourceValues(resourceValues)
    }

    public func installAndActivate(
        modelID: String,
        mirrorPrefix: String,
        forceReinstall: Bool = false,
        onActivated: @escaping @MainActor (String) -> Void
    ) {
        guard !isBusy else { return }
        let preset = LocalONNXModelCatalog.preset(id: modelID)

        activeTask?.cancel()
        isBusy = true
        activeModelDownloadID = modelID
        downloadProgress = 0
        downloadDetailText = nil
        feedbackMessage = nil
        errorMessage = nil

        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isBusy = false
                self.activeModelDownloadID = nil
                self.activeStageTitle = nil
                self.activeDownloadTask = nil
                self.activeSession = nil
            }

            do {
                try self.ensureBaseDirectoryExcludedFromBackup()

                if Self.resolveRuntimePaths() == nil {
                    #if arch(arm64)
                    let isARM64 = true
                    #else
                    let isARM64 = false
                    #endif
                    let rawURL = LocalONNXModelCatalog.runtimeArchiveURL(isARM64: isARM64)
                    self.activeStageTitle = "步骤 1/2：正在下载推理运行时 sherpa-onnx \(LocalONNXModelCatalog.runtimeVersion) (~19 MB)"
                    try await self.downloadAndInstallRuntime(rawURL: rawURL, mirrorPrefix: mirrorPrefix)
                    self.refreshInventory()
                }

                try Task.checkCancellation()

                if forceReinstall || LocalONNXModelCatalog.discoverModelFiles(
                    in: Self.modelDirectoryURL(id: preset.id),
                    architecture: preset.architecture,
                    preferInt8: preset.preferInt8
                ) == nil {
                    self.activeStageTitle = "步骤 2/2：正在下载模型「\(preset.shortName)」(~\(preset.approxSizeMB) MB)"
                    self.downloadProgress = 0
                    self.downloadDetailText = nil
                    try await self.downloadAndInstallModel(preset: preset, mirrorPrefix: mirrorPrefix)
                }

                self.refreshInventory()
                self.feedbackMessage = "「\(preset.name)」已下载安装并设为主用离线模型，无需重启即可使用"
                onActivated(preset.id)
            } catch is CancellationError {
                self.feedbackMessage = "已取消本地模型下载"
            } catch {
                self.errorMessage = "安装失败：\(error.localizedDescription)"
            }
        }
    }

    public func installSpeakerModel(mirrorPrefix: String) {
        guard !isBusy else { return }
        let spk = LocalONNXModelCatalog.speakerEmbeddingPreset

        activeTask?.cancel()
        isBusy = true
        activeModelDownloadID = spk.id
        downloadProgress = 0
        downloadDetailText = nil
        feedbackMessage = nil
        errorMessage = nil

        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isBusy = false
                self.activeModelDownloadID = nil
                self.activeStageTitle = nil
                self.activeDownloadTask = nil
                self.activeSession = nil
            }

            do {
                try self.ensureBaseDirectoryExcludedFromBackup()

                if Self.resolveRuntimePaths() == nil {
                    #if arch(arm64)
                    let isARM64 = true
                    #else
                    let isARM64 = false
                    #endif
                    let rawURL = LocalONNXModelCatalog.runtimeArchiveURL(isARM64: isARM64)
                    self.activeStageTitle = "步骤 1/2：正在下载推理运行时 sherpa-onnx \(LocalONNXModelCatalog.runtimeVersion) (~19 MB)"
                    try await self.downloadAndInstallRuntime(rawURL: rawURL, mirrorPrefix: mirrorPrefix)
                    self.refreshInventory()
                }

                try Task.checkCancellation()

                self.activeStageTitle = "正在下载声纹模型「\(spk.name)」(~\(spk.approxSizeMB) MB)"
                self.downloadProgress = 0
                self.downloadDetailText = nil
                try await self.downloadAndInstallSpeakerModel(mirrorPrefix: mirrorPrefix)

                self.refreshInventory()
                self.feedbackMessage = "「\(spk.name)」已安装，下次开启听窗时自动加载"
            } catch is CancellationError {
                self.feedbackMessage = "已取消声纹模型下载"
            } catch {
                self.errorMessage = "声纹模型安装失败：\(error.localizedDescription)"
            }
        }
    }

    public func deleteSpeakerModel() {
        try? FileManager.default.removeItem(at: Self.speakerModelFileURL())
        refreshInventory()
        feedbackMessage = "已删除 CAM++ 中文声纹模型，将自动回退至原生轻量声纹区分"
    }

    public func cancelActiveDownload() {
        guard isBusy else { return }
        activeDownloadTask?.cancel()
        activeSession?.invalidateAndCancel()
        activeTask?.cancel()
        // 等当前任务的 defer 释放会话后再允许下一次安装，避免旧任务清掉新下载。
        activeStageTitle = "正在取消…"
        downloadProgress = 0
        downloadDetailText = nil
    }

    public func importLocalArchive(
        url: URL,
        targetModelID: String?,
        onActivated: @escaping @MainActor (String) -> Void
    ) {
        guard !isBusy else { return }
        isBusy = true
        activeStageTitle = "正在校验并导入本地压缩包 / 目录…"
        feedbackMessage = nil
        errorMessage = nil

        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isBusy = false
                self.activeStageTitle = nil
                self.downloadProgress = 0
            }

            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
            }

            do {
                let fm = FileManager.default
                let staging = Self.baseDirectoryURL().appendingPathComponent(".import-\(UUID().uuidString)", isDirectory: true)
                try fm.createDirectory(at: staging, withIntermediateDirectories: true)
                defer { try? fm.removeItem(at: staging) }

                var isDir: ObjCBool = false
                if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                    try Self.copyDirectoryContents(from: url, to: staging)
                } else {
                    try await Self.runTarExtract(archive: url, into: staging)
                }
                try Task.checkCancellation()
                Self.clearQuarantineAndMakeExecutable(in: staging)

                if Self.resolveRuntimePaths(in: staging) != nil {
                    let finalRuntime = Self.runtimeDirectoryURL()
                    try? fm.removeItem(at: finalRuntime)
                    try fm.createDirectory(at: finalRuntime.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.moveItem(at: staging, to: finalRuntime)
                    self.refreshInventory()
                    self.feedbackMessage = "已成功导入本地 sherpa-onnx 推理运行时"
                    if let firstInstalled = self.installedModelIDs.first {
                        onActivated(firstInstalled)
                    }
                    return
                }

                let matchedPreset: LocalONNXModelPreset?
                if let explicit = targetModelID.map(LocalONNXModelCatalog.preset(id:)),
                   explicit.architecture != .senseVoice,
                   LocalONNXModelCatalog.discoverModelFiles(in: staging, architecture: explicit.architecture) != nil {
                    matchedPreset = explicit
                } else {
                    matchedPreset = LocalONNXModelCatalog.inferPreset(forExtractedDirectory: staging)
                }

                guard let preset = matchedPreset else {
                    throw NSError(
                        domain: "app.tally.onnx-import",
                        code: -3,
                        userInfo: [NSLocalizedDescriptionKey: "未检测到有效的 sherpa-onnx 运行时或完整的 ONNX 模型，请检查权重及词表/tokenizer 文件。"]
                    )
                }

                let finalModel = Self.modelDirectoryURL(id: preset.id)
                try? fm.removeItem(at: finalModel)
                try fm.createDirectory(at: finalModel.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: staging, to: finalModel)
                self.refreshInventory()
                onActivated(preset.id)
                self.feedbackMessage = self.isRuntimeInstalled
                    ? "已导入并启用离线模型「\(preset.name)」"
                    : "已导入模型权重「\(preset.name)」，请再点一次「下载运行时」或导入 sherpa-onnx 运行时包"
            } catch is CancellationError {
                self.feedbackMessage = "已取消本地模型导入"
            } catch {
                self.errorMessage = "导入失败：\(error.localizedDescription)"
            }
        }
    }

    public func deleteModel(id: String) {
        let dir = Self.modelDirectoryURL(id: id)
        try? FileManager.default.removeItem(at: dir)
        refreshInventory()
        feedbackMessage = "已删除本地模型权重并释放磁盘空间"
    }

    public func revealStorageInFinder() {
        let base = Self.baseDirectoryURL()
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([base])
    }

    public func testModel(id: String, localeIdentifier: String) async -> (ok: Bool, message: String) {
        guard let bundle = Self.resolveLaunchBundle(modelID: id) else {
            return (false, "当前模型或推理运行时尚未安装完整")
        }
        isTesting = true
        defer { isTesting = false }

        let service = LocalONNXSTTService()
        defer { service.stop() }
        let startedAt = Date()
        do {
            try await service.start(bundle: bundle, localeIdentifier: localeIdentifier)
            try await service.runSelfTestPing()
            let elapsed = Date().timeIntervalSince(startedAt)
            return (true, String(format: "离线自检通过（%@ 加载耗时 %.1fs，WebSocket 推理闭环正常）", bundle.preset.shortName, elapsed))
        } catch {
            return (false, "自检失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Private Download & Extraction Helpers

    private func downloadAndInstallRuntime(rawURL: String, mirrorPrefix: String) async throws {
        let fm = FileManager.default
        let stagingArchive = Self.baseDirectoryURL().appendingPathComponent(".runtime-\(UUID().uuidString).tar.bz2")
        let stagingDir = Self.baseDirectoryURL().appendingPathComponent(".runtime-extract-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? fm.removeItem(at: stagingArchive)
            try? fm.removeItem(at: stagingDir)
        }

        _ = try await downloadFileWithFallback(rawURL: rawURL, mirrorPrefix: mirrorPrefix, to: stagingArchive, expectBZip2: true)
        try Task.checkCancellation()

        activeStageTitle = "正在解压并校验运行时工具链…"
        downloadDetailText = nil
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        try await Self.runTarExtract(archive: stagingArchive, into: stagingDir)
        try Task.checkCancellation()
        Self.clearQuarantineAndMakeExecutable(in: stagingDir)

        guard Self.resolveRuntimePaths(in: stagingDir) != nil else {
            throw NSError(
                domain: "app.tally.onnx",
                code: -4,
                userInfo: [NSLocalizedDescriptionKey: "解压后未找到 sherpa-onnx-offline-websocket-server 可执行文件"]
            )
        }

        let finalRuntime = Self.runtimeDirectoryURL()
        try? fm.removeItem(at: finalRuntime)
        try fm.createDirectory(at: finalRuntime.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: stagingDir, to: finalRuntime)
    }

    private func downloadAndInstallModel(preset: LocalONNXModelPreset, mirrorPrefix: String) async throws {
        let fm = FileManager.default
        let stagingArchive = Self.baseDirectoryURL().appendingPathComponent(".model-\(UUID().uuidString).tar.bz2")
        let stagingDir = Self.baseDirectoryURL().appendingPathComponent(".model-extract-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? fm.removeItem(at: stagingArchive)
            try? fm.removeItem(at: stagingDir)
        }

        _ = try await downloadFileWithFallback(rawURL: preset.downloadURLString, mirrorPrefix: mirrorPrefix, to: stagingArchive, expectBZip2: true)
        try Task.checkCancellation()

        activeStageTitle = "正在解压模型「\(preset.shortName)」…"
        downloadDetailText = nil
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        try await Self.runTarExtract(archive: stagingArchive, into: stagingDir)
        try Task.checkCancellation()
        Self.clearQuarantineAndMakeExecutable(in: stagingDir)

        guard LocalONNXModelCatalog.discoverModelFiles(
            in: stagingDir,
            architecture: preset.architecture,
            preferInt8: preset.preferInt8
        ) != nil else {
            throw NSError(
                domain: "app.tally.onnx",
                code: -5,
                userInfo: [NSLocalizedDescriptionKey: "解压完成但未检测到预期的 ONNX 权重与词表/tokenizer 文件"]
            )
        }

        let finalModel = Self.modelDirectoryURL(id: preset.id)
        try? fm.removeItem(at: finalModel)
        try fm.createDirectory(at: finalModel.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: stagingDir, to: finalModel)
    }

    private func downloadAndInstallSpeakerModel(mirrorPrefix: String) async throws {
        let fm = FileManager.default
        let spk = LocalONNXModelCatalog.speakerEmbeddingPreset
        let stagingFile = Self.baseDirectoryURL().appendingPathComponent(".speaker-\(UUID().uuidString).onnx")
        defer {
            try? fm.removeItem(at: stagingFile)
        }

        _ = try await downloadFileWithFallback(rawURL: spk.downloadURLString, mirrorPrefix: mirrorPrefix, to: stagingFile, expectBZip2: false)
        try Task.checkCancellation()

        let finalURL = Self.speakerModelFileURL()
        try fm.createDirectory(at: finalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: finalURL)
        try fm.moveItem(at: stagingFile, to: finalURL)
    }

    // 固定官方发布包的 SHA-256：运行时包含可执行文件，CAM++ 权重会直接交给进程内的原生库。
    private nonisolated static let downloadDigests = [
        "sherpa-onnx-v2.0.3-osx-arm64-shared-no-tts.tar.bz2": "611aee84500fbc8a1295c05c15afeefa74380602ddc1a212e8a703cfe76981fd",
        "sherpa-onnx-v2.0.3-osx-x64-shared-no-tts.tar.bz2": "d44a9a15dfd318e4db403676056fd89a4984b363dd466a74f130928eb62a325d",
        "3dspeaker_speech_campplus_sv_zh-cn_16k-common.onnx": "e6af4d4c444f3dab01d991bb9b7d5af98eb979e329f6c8880a19d5553561ed25"
    ]

    private nonisolated static func verifyFile(_ file: URL, named name: String) throws {
        guard let expected = downloadDigests[name] else { return }
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard actual == expected else {
            throw NSError(domain: "app.tally.onnx-download", code: -9,
                          userInfo: [NSLocalizedDescriptionKey: "文件校验失败，请重新下载 \(name)"])
        }
    }

    nonisolated public static func loadSpeakerEmbedder() async -> SherpaONNXSpeakerEmbedder? {
        guard let runtime = resolveRuntimePaths() else { return nil }
        let model = speakerModelFileURL()
        guard (try? verifyFile(model, named: model.lastPathComponent)) != nil else { return nil }
        return SherpaONNXSpeakerEmbedder(libDirectory: runtime.libDirectory, modelFileURL: model)
    }

    private func downloadFileWithFallback(
        rawURL: String,
        mirrorPrefix: String,
        to destinationURL: URL,
        expectBZip2: Bool
    ) async throws -> URL {
        let candidates = LocalONNXModelCatalog.candidateDownloadURLs(for: rawURL, mirrorPrefix: mirrorPrefix)
        guard !candidates.isEmpty else {
            throw NSError(domain: "app.tally.onnx", code: -1, userInfo: [NSLocalizedDescriptionKey: "下载地址无效"])
        }

        var lastError: Error?
        for (idx, url) in candidates.enumerated() {
            try Task.checkCancellation()
            if idx > 0 {
                downloadProgress = 0
                downloadDetailText = "正在切换备用源重试 (\(idx + 1)/\(candidates.count))…"
            }
            do {
                let downloaded = try await downloadArchive(from: url, to: destinationURL)
                let prefix = Self.readPrefixBytes(at: downloaded, maxBytes: 128)
                if expectBZip2 {
                    guard LocalONNXModelCatalog.isValidBZip2Header(prefix) else {
                        throw NSError(
                            domain: "app.tally.onnx-download",
                            code: -6,
                            userInfo: [NSLocalizedDescriptionKey: "下载内容不是有效的 .tar.bz2 压缩包（可能被镜像拦截）"]
                        )
                    }
                } else {
                    guard !LocalONNXModelCatalog.isLikelyHTMLPayload(prefix) else {
                        throw NSError(
                            domain: "app.tally.onnx-download",
                            code: -7,
                            userInfo: [NSLocalizedDescriptionKey: "下载内容疑似网页错误页而非有效 ONNX 权重"]
                        )
                    }
                }
                if let name = URL(string: rawURL)?.lastPathComponent {
                    try await Task.detached { try Self.verifyFile(downloaded, named: name) }.value
                }
                return downloaded
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if (error as NSError).code == NSURLErrorCancelled {
                    throw CancellationError()
                }
                lastError = error
                try? FileManager.default.removeItem(at: destinationURL)
            }
        }
        throw lastError ?? NSError(domain: "app.tally.onnx-download", code: -8, userInfo: [NSLocalizedDescriptionKey: "所有下载源均失败"])
    }

    private nonisolated static func readPrefixBytes(at url: URL, maxBytes: Int) -> Data {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return Data() }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: maxBytes)) ?? Data()
    }

    private func downloadArchive(from url: URL, to destinationURL: URL) async throws -> URL {
        defer {
            activeSession?.finishTasksAndInvalidate()
            activeSession = nil
            activeDownloadTask = nil
        }
        return try await withCheckedThrowingContinuation { continuation in
            let delegate = ArchiveDownloadDelegate(
                destinationURL: destinationURL,
                continuation: continuation
            ) { [weak self] written, expected in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let writtenStr = ByteCountFormatter.string(fromByteCount: written, countStyle: .file)
                    if expected > 0 {
                        self.downloadProgress = min(1.0, max(0.0, Double(written) / Double(expected)))
                        let expectedStr = ByteCountFormatter.string(fromByteCount: expected, countStyle: .file)
                        self.downloadDetailText = "\(writtenStr) / \(expectedStr)"
                    } else {
                        self.downloadDetailText = "已下载 \(writtenStr)"
                    }
                }
            }
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 60
            cfg.timeoutIntervalForResource = 1800
            let session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
            let task = session.downloadTask(with: url)
            self.activeSession = session
            self.activeDownloadTask = task
            task.resume()
        }
    }

    private nonisolated static func runTarExtract(archive: URL, into destinationDir: URL) async throws {
        try await Task.detached(priority: .userInitiated) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            proc.arguments = ["-xf", archive.path, "-C", destinationDir.path]
            let errPipe = Pipe()
            proc.standardError = errPipe
            try proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus != 0 {
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                let msg = String(data: errData, encoding: .utf8) ?? "tar exit \(proc.terminationStatus)"
                throw NSError(
                    domain: "app.tally.tar",
                    code: Int(proc.terminationStatus),
                    userInfo: [NSLocalizedDescriptionKey: "解包失败：\(msg.trimmingCharacters(in: .whitespacesAndNewlines))"]
                )
            }
        }.value
    }

    private nonisolated static func clearQuarantineAndMakeExecutable(in directory: URL) {
        let xattr = Process()
        xattr.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        xattr.arguments = ["-dr", "com.apple.quarantine", directory.path]
        xattr.standardError = FileHandle.nullDevice
        try? xattr.run()
        xattr.waitUntilExit()

        if let serverURL = findFile(named: "sherpa-onnx-offline-websocket-server", under: directory, maxDepth: 4) {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: serverURL.path)
        }
    }

    private nonisolated static func copyDirectoryContents(from src: URL, to dst: URL) throws {
        let fm = FileManager.default
        let items = try fm.contentsOfDirectory(at: src, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        for item in items {
            let target = dst.appendingPathComponent(item.lastPathComponent)
            try fm.copyItem(at: item, to: target)
        }
    }

    private nonisolated static func findFile(named targetName: String, under directory: URL, maxDepth: Int) -> URL? {
        let fm = FileManager.default
        func visit(_ dir: URL, depth: Int) -> URL? {
            guard depth <= maxDepth else { return nil }
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else {
                return nil
            }
            for item in items {
                let vals = try? item.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
                if item.lastPathComponent == targetName && vals?.isDirectory != true {
                    return item
                }
                if vals?.isDirectory == true, let found = visit(item, depth: depth + 1) {
                    return found
                }
            }
            return nil
        }
        return visit(directory, depth: 0)
    }

    private static func directorySize(at url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               values.isRegularFile == true,
               let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }
}
