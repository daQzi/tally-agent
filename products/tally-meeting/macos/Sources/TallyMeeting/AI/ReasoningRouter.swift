import TallyMeetingCore
import TallySharedUI
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

public enum ReasoningRouterError: Error, LocalizedError, Sendable {
    case providerUnavailable(String)
    case invalidEndpoint(String)
    case httpError(Int, String)
    case cliNotFound(String)
    case emptyResponse

    public var errorDescription: String? {
        switch self {
        case let .providerUnavailable(msg):
            return msg
        case let .invalidEndpoint(url):
            return "接口地址格式无效：\(url)"
        case let .httpError(code, body):
            return "接口返回错误 (HTTP \(code))：\(body)"
        case let .cliNotFound(cmd):
            return "未在本机 PATH 中找到只读 CLI 工具「\(cmd)」，请确认已安装或切换其他推理后端。"
        case .emptyResponse:
            return "模型未返回任何有效内容。"
        }
    }
}

/// 四通道统一流式推理路由器：Apple 端侧模型 / 自带 Key OpenAI SSE / Ollama / 只读 CLI Agent
public final class ReasoningRouter: Sendable {
    public init() {}

    public func isAppleIntelligenceAvailable() -> Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return SystemLanguageModel.default.isAvailable
        }
        #endif
        return false
    }

    public func streamAnswer(
        prompt: FusedCopilotPrompt,
        config: ListenSettingsConfig,
        apiKey: String,
        attachedImageJPEG: Data? = nil,
        additionalImageJPEGs: [Data] = []
    ) -> AsyncThrowingStream<String, Error> {
        streamPiAnswer(prompt: prompt, config: config, apiKey: apiKey, attachedImageJPEG: attachedImageJPEG,
            additionalImageJPEGs: additionalImageJPEGs, fast: false)
    }

    private func streamPiAnswer(
        prompt: FusedCopilotPrompt,
        config: ListenSettingsConfig,
        apiKey: String,
        attachedImageJPEG: Data?,
        additionalImageJPEGs: [Data],
        fast: Bool
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    if !fast && config.preferredProvider == .localCLIAgent {
                        // Legacy explicit CLI runs outside the agent, never as an agent tool or fallback.
                        try await self.streamReadOnlyCLI(prompt: prompt, config: config, commandOverride: nil,
                            workspacePath: nil, continuation: continuation)
                    } else {
                        let images = [attachedImageJPEG].compactMap { $0 } + additionalImageJPEGs
                        do {
                            try await PiRuntime.run(prompt: prompt, config: config, apiKey: apiKey, images: images,
                                fast: fast, native: self.appleAnswer) { delta in
                                continuation.yield(delta)
                            }
                        } catch {
                            try Task.checkCancellation()
                            guard !fast, config.preferredProvider == .openAICompatible, config.fallbackProviderEnabled else { throw error }
                            var local = config
                            local.preferredProvider = self.isAppleIntelligenceAvailable() ? .appleIntelligence : .ollama
                            try await PiRuntime.run(prompt: prompt, config: local, apiKey: "", images: images,
                                native: self.appleAnswer) { delta in
                                continuation.yield(delta)
                            }
                        }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// 深脑代码库专家通道：始终在只读安全沙盒参数下检索用户绑定的本地项目目录
    public func streamDeepBrainCodebase(
        prompt: FusedCopilotPrompt,
        config: ListenSettingsConfig
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await self.streamReadOnlyCLI(
                        prompt: prompt,
                        config: config,
                        commandOverride: config.deepBrainCLICommand,
                        workspacePath: config.deepBrainWorkspacePath,
                        continuation: continuation
                    )
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    /// System 1 极速快脑通道：零 MCP 工具注入，优先使用快速轻量模型与低思考模式
    public func streamFastAgentTurn(
        prompt: FusedCopilotPrompt,
        config: ListenSettingsConfig,
        apiKey: String,
        attachedImageJPEG: Data? = nil,
        additionalImageJPEGs: [Data] = []
    ) -> AsyncThrowingStream<String, Error> {
        streamPiAnswer(prompt: prompt, config: config, apiKey: apiKey, attachedImageJPEG: attachedImageJPEG,
            additionalImageJPEGs: additionalImageJPEGs, fast: true)
    }

    public func testConnection(config: ListenSettingsConfig, apiKey: String) async -> (ok: Bool, message: String) {
        switch config.preferredProvider {
        case .appleIntelligence:
            #if canImport(FoundationModels)
            if #available(macOS 26.0, *) {
                let model = SystemLanguageModel.default
                if model.isAvailable {
                    return (true, "Apple 端侧模型已就绪，可直接零费用离线推理。")
                }
                return (false, "系统已支持 Apple Intelligence 框架，但当前状态不可用（请检查“系统设置 -> Apple 智能与 Siri”是否开启并完成下载）。")
            }
            #endif
            return (false, "当前 macOS 版本低于 26.0，不支持 Apple FoundationModels，请改用 OpenAI 兼容 Key 或 Ollama。")

        case .openAICompatible:
            let probePrompt = FusedCopilotPrompt(
                systemInstructions: "请仅回复两个字：正常。",
                userPrompt: "连通性测试",
                citedSourceTitles: []
            )
            var directConfig = config
            directConfig.fallbackProviderEnabled = false
            do {
                var collected = ""
                for try await delta in streamAnswer(prompt: probePrompt, config: directConfig, apiKey: apiKey) {
                    collected.append(delta)
                    if collected.count >= 24 { break }
                }
                return collected.isEmpty
                    ? (false, "接口已连接但未收到回复内容。")
                    : (true, "OpenAI 兼容接口连通正常（模型：\(config.openAIModel)）。")
            } catch {
                return (false, error.localizedDescription)
            }

        case .ollama:
            guard let url = normalizedURL(base: config.ollamaBaseURL, suffix: "/api/tags") else {
                return (false, "Ollama 地址无效：\(config.ollamaBaseURL)")
            }
            var request = URLRequest(url: url, timeoutInterval: 8)
            request.httpMethod = "GET"
            do {
                let (_, response) = try await URLSession.shared.data(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                if (200..<300).contains(code) {
                    return (true, "本机 Ollama 服务在线（目标模型：\(config.ollamaModel)）。")
                }
                return (false, "Ollama 服务返回 HTTP \(code)。")
            } catch {
                return (false, "无法连接 Ollama（请确认 `ollama serve` 已启动）：\(error.localizedDescription)")
            }

        case .localCLIAgent:
            let cmd = config.localCLICommand.trimmingCharacters(in: .whitespacesAndNewlines)
            if let path = Self.resolveAllowlistedCLIExecutable(cmd) {
                return (true, "已检测到只读 CLI 可执行文件：\(path)")
            }
            return (false, "未检测到「\(cmd)」命令，请安装后再试或改用其他通道。")
        }
    }

    // MARK: - Provider 1: Apple FoundationModels

    private func appleAnswer(_ prompt: FusedCopilotPrompt) async throws -> String {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            guard SystemLanguageModel.default.isAvailable else {
                throw ReasoningRouterError.providerUnavailable("Apple 端侧模型当前不可用，请检查系统“Apple 智能”开关或改用其他通道。")
            }
            let session = LanguageModelSession(instructions: prompt.systemInstructions)
            return try await session.respond(to: prompt.userPrompt).content
        }
        #endif
        throw ReasoningRouterError.providerUnavailable("当前系统低于 macOS 26，无法启用 Apple FoundationModels，请切换 OpenAI Key / Ollama。")
    }

    // MARK: - Provider 4: Read-Only Local CLI Agent (Allowlisted)

    private func streamReadOnlyCLI(
        prompt: FusedCopilotPrompt,
        config: ListenSettingsConfig,
        commandOverride: String?,
        workspacePath: String?,
        continuation: AsyncThrowingStream<String, Error>.Continuation
    ) async throws {
        let rawCmd = commandOverride ?? config.localCLICommand
        let cmdName = rawCmd.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let executablePath = Self.resolveAllowlistedCLIExecutable(cmdName) else {
            throw ReasoningRouterError.cliNotFound(cmdName)
        }

        let workingDir: URL
        let expandedWorkspace = (workspacePath ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var isDir: ObjCBool = false
        if !expandedWorkspace.isEmpty {
            let resolvedPath = (expandedWorkspace as NSString).expandingTildeInPath
            if FileManager.default.fileExists(atPath: resolvedPath, isDirectory: &isDir), isDir.boolValue {
                workingDir = URL(fileURLWithPath: resolvedPath, isDirectory: true)
            } else {
                throw ReasoningRouterError.providerUnavailable("绑定的代码库目录不存在或无权访问：\(expandedWorkspace)")
            }
        } else {
            let isolatedDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("dingpin-cli-readonly", isDirectory: true)
            try? FileManager.default.createDirectory(at: isolatedDir, withIntermediateDirectories: true)
            workingDir = isolatedDir
        }

        let combinedPrompt = """
        \(prompt.systemInstructions)

        \(prompt.userPrompt)
        """

        let args: [String]
        switch cmdName {
        case "claude":
            args = ["-p", "--permission-mode", "plan", combinedPrompt]
        case "codex":
            args = ["exec", "--sandbox", "read-only", "--skip-git-repo-check", combinedPrompt]
        case "ollama":
            args = ["run", config.ollamaModel, combinedPrompt]
        default:
            throw ReasoningRouterError.cliNotFound(cmdName)
        }

        final class CLIOutputState: @unchecked Sendable {
            private let lock = NSLock()
            private var yielded = false
            func markYielded() { lock.withLock { yielded = true } }
            func hasYielded() -> Bool { lock.withLock { yielded } }
        }

        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executablePath)
            process.arguments = args
            process.currentDirectoryURL = workingDir

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe
            process.standardInput = FileHandle.nullDevice

            let outputState = CLIOutputState()

            stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8), !chunk.isEmpty else {
                    return
                }
                outputState.markYielded()
                continuation.yield(chunk)
            }

            process.terminationHandler = { proc in
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                let remaining = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                if !remaining.isEmpty, let tail = String(data: remaining, encoding: .utf8), !tail.isEmpty {
                    outputState.markYielded()
                    continuation.yield(tail)
                }
                let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let didYield = outputState.hasYielded()

                if proc.terminationStatus == 0 {
                    if didYield {
                        done.resume(returning: ())
                    } else {
                        done.resume(throwing: ReasoningRouterError.emptyResponse)
                    }
                } else {
                    done.resume(throwing: ReasoningRouterError.providerUnavailable("CLI「\(cmdName)」退出码 \(proc.terminationStatus)：\(errText)"))
                }
            }

            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try process.run()
                } catch {
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    done.resume(throwing: error)
                }
            }
        }
    }

    private func normalizedURL(base: String, suffix: String) -> URL? {
        var trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        if trimmed.isEmpty { return nil }
        if !trimmed.hasSuffix(suffix) {
            trimmed += suffix
        }
        return URL(string: trimmed)
    }

    public static func resolveAllowlistedCLIExecutable(_ command: String) -> String? {
        let allowlisted: Set<String> = ["claude", "codex", "ollama"]
        guard allowlisted.contains(command) else { return nil }

        var searchDirs = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "\(NSHomeDirectory())/.local/bin",
            "\(NSHomeDirectory())/.npm-global/bin"
        ]
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            searchDirs.append(contentsOf: pathEnv.components(separatedBy: ":"))
        }

        for dir in searchDirs where !dir.isEmpty {
            let candidate = (dir as NSString).appendingPathComponent(command)
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }
}
