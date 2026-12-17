import Darwin
import DingPinCore
import Foundation

/// One isolated Pi turn per request, backed by a warm `--daemon` worker pool
/// (zero Node.js cold start on Apple Intelligence `native` and minimal latency for remote/Ollama).
enum PiRuntime {
    typealias Execute = @Sendable (String, [String: JSONValue]) async -> MCPToolCallResult
    typealias Emit = @Sendable (AgentStreamEvent) -> Void

    private struct Message: Encodable {
        let role: String
        let text: String
    }
    private struct Tool: Encodable {
        let name: String
        let description: String
        let parameters: [String: JSONValue]
    }
    private struct Request: Encodable {
        let provider: String
        let model: String
        let baseURL: String
        let apiKey: String
        let system: String
        let prompt: String
        let fast: Bool
        let history: [Message]
        let images: [Data]
        let tools: [Tool]
    }
    private struct DaemonRequestEnvelope: Encodable {
        let reqId: String
        let type: String
        let payload: Request
    }
    private struct DaemonResponseEnvelope: Encodable {
        let reqId: String
        let type: String
        let payload: Response
    }
    private struct Event: Decodable {
        let reqId: String?
        let type: String
        let text: String?
        let id: String?
        let name: String?
        let args: [String: JSONValue]?
    }
    private struct Response: Encodable {
        let id: String?
        let text: String
        let error: Bool
    }

    private final class PiDaemonWorker: @unchecked Sendable {
        let nodeURL: URL
        let scriptURL: URL
        private let process: Process
        private let input: FileHandle
        private let output: FileHandle
        private let stateLock = NSLock()
        private let ioQueue = DispatchQueue(label: "app.tally.pi.worker.io", qos: .userInitiated)
        private var readBuffer = Data()
        private var isClosed = false

        init(nodeURL: URL, scriptURL: URL) throws {
            self.nodeURL = nodeURL
            self.scriptURL = scriptURL
            let process = Process()
            let stdin = Pipe()
            let stdout = Pipe()
            process.executableURL = nodeURL
            process.arguments = [scriptURL.path, "--daemon"]
            process.environment = [:]
            process.currentDirectoryURL = scriptURL.deletingLastPathComponent()
            process.standardInput = stdin
            process.standardOutput = stdout
            process.standardError = FileHandle.nullDevice
            let inputHandle = stdin.fileHandleForWriting
            _ = fcntl(inputHandle.fileDescriptor, F_SETNOSIGPIPE, 1)
            try process.run()
            self.process = process
            self.input = inputHandle
            self.output = stdout.fileHandleForReading
        }

        deinit {
            terminate()
        }

        var isAlive: Bool {
            stateLock.withLock { !isClosed } && process.isRunning
        }

        func writeLine(_ value: some Encodable) throws {
            var data = try JSONEncoder().encode(value)
            data.append(0x0a)
            try input.write(contentsOf: data)
        }

        func readLine() async throws -> String? {
            try await withCheckedThrowingContinuation { continuation in
                ioQueue.async { [self] in
                    while true {
                        if let nl = self.readBuffer.firstIndex(of: 0x0a) {
                            let lineData = self.readBuffer.subdata(in: self.readBuffer.startIndex..<nl)
                            self.readBuffer.removeSubrange(self.readBuffer.startIndex...nl)
                            let line = String(data: lineData, encoding: .utf8)?
                                .trimmingCharacters(in: CharacterSet(charactersIn: "\r")) ?? ""
                            continuation.resume(returning: line)
                            return
                        }
                        if self.stateLock.withLock({ self.isClosed }) {
                            continuation.resume(returning: nil)
                            return
                        }
                        let chunk = self.output.availableData
                        if chunk.isEmpty {
                            self.stateLock.withLock { self.isClosed = true }
                            if self.readBuffer.isEmpty {
                                continuation.resume(returning: nil)
                            } else {
                                let tail = String(data: self.readBuffer, encoding: .utf8)?
                                    .trimmingCharacters(in: CharacterSet(charactersIn: "\r")) ?? ""
                                self.readBuffer.removeAll()
                                continuation.resume(returning: tail)
                            }
                            return
                        }
                        self.readBuffer.append(chunk)
                    }
                }
            }
        }

        func terminate() {
            let shouldStop = stateLock.withLock { () -> Bool in
                if isClosed { return false }
                isClosed = true
                return true
            }
            guard shouldStop else { return }
            try? input.close()
            if process.isRunning {
                process.terminate()
            }
        }
    }

    private actor PiWorkerPool {
        static let shared = PiWorkerPool()
        private var idle: [PiDaemonWorker] = []
        private let maxIdle = 2

        func acquire(node: URL, script: URL) throws -> (worker: PiDaemonWorker, reused: Bool) {
            while let worker = idle.popLast() {
                if worker.isAlive && worker.nodeURL == node && worker.scriptURL == script {
                    return (worker, true)
                }
                worker.terminate()
            }
            return (try PiDaemonWorker(nodeURL: node, scriptURL: script), false)
        }

        func release(_ worker: PiDaemonWorker, healthy: Bool) {
            if healthy && worker.isAlive && idle.count < maxIdle {
                idle.append(worker)
            } else {
                worker.terminate()
            }
        }

        func shutdownAll() {
            for worker in idle {
                worker.terminate()
            }
            idle.removeAll()
        }
    }

    static func shutdownPool() async {
        await PiWorkerPool.shared.shutdownAll()
    }

    private static func runtime() throws -> (URL, URL) {
        let bundle = Bundle.main
        if let node = bundle.url(forAuxiliaryExecutable: "TallyPi"),
           let script = bundle.url(forResource: "agent", withExtension: "mjs", subdirectory: "Pi") {
            return (node, script)
        }
        #if DEBUG
        // Unbundled SwiftPM executables use the same pinned build as the .app.
        if bundle.bundleURL.pathExtension != "app" {
            #if arch(arm64)
            let arch = "arm64"
            #else
            let arch = "x64"
            #endif
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("../../../../../shared/pi/dist/darwin-\(arch)").standardizedFileURL
            if FileManager.default.isExecutableFile(atPath: root.appendingPathComponent("node").path) {
                return (root.appendingPathComponent("node"), root.appendingPathComponent("agent.mjs"))
            }
        }
        #endif
        throw ReasoningRouterError.providerUnavailable("找不到 Pi 运行组件，请重新安装 Tally。")
    }

    static func run(
        prompt: FusedCopilotPrompt, config: ListenSettingsConfig, apiKey: String,
        history: [AgentChatMessage] = [], images: [Data] = [], fast: Bool = false,
        tools: [MCPToolDefinition] = [], executeTool: Execute? = nil,
        native: @Sendable (FusedCopilotPrompt) async throws -> String, emit: Emit
    ) async throws {
        let provider: String, model: String, base: String, key: String
        switch config.preferredProvider {
        case .appleIntelligence:
            provider = "native"; model = "Apple"; base = ""; key = ""
        case .openAICompatible:
            base = config.openAIBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            provider = URL(string: base)?.host?.lowercased() == "api.anthropic.com" ? "anthropic" : "openai"
            let override = config.fastModelName.trimmingCharacters(in: .whitespacesAndNewlines)
            model = fast && !override.isEmpty ? override : config.openAIModel.trimmingCharacters(in: .whitespacesAndNewlines)
            key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { throw ReasoningRouterError.providerUnavailable("请在设置中填写当前模型的 API Key。") }
        case .ollama:
            provider = "ollama"; key = ""; base = config.ollamaBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            model = config.ollamaModel.trimmingCharacters(in: .whitespacesAndNewlines)
        case .localCLIAgent:
            throw ReasoningRouterError.providerUnavailable("请为 Pi 选择模型，不能直接运行命令行工具。")
        }
        guard !model.isEmpty else { throw ReasoningRouterError.providerUnavailable("请先选择一个模型。") }
        let turns = history.filter { ($0.role == .user || $0.role == .assistant) && !$0.text.isEmpty }
            .suffix(6).map { Message(role: $0.role.rawValue, text: String($0.text.prefix(1200))) }

        // Handle Apple Intelligence directly in Swift without spawning Node.js.
        if provider == "native" {
            try Task.checkCancellation()
            let context = turns.map { "\($0.role): \($0.text)\n" }.joined()
            let text = try await native(FusedCopilotPrompt(
                systemInstructions: prompt.systemInstructions,
                userPrompt: context + prompt.userPrompt,
                citedSourceTitles: prompt.citedSourceTitles
            ))
            try Task.checkCancellation()
            guard !text.isEmpty else { throw ReasoningRouterError.emptyResponse }
            emit(.textDelta(text))
            return
        }

        let grants = tools.filter { tool in
            executeTool != nil && (tool.isWorkspaceLookup ||
                (tool.serverName == "tally_local" && tool.toolName == "read" && tool.readOnlyHint != false))
        }.prefix(32).map { tool in
            Tool(name: tool.qualifiedName, description: tool.description, parameters: tool.inputSchema.isEmpty
                ? ["type": .string("object"), "properties": .object([:])] : tool.inputSchema)
        }
        let request = Request(provider: provider, model: model, baseURL: base, apiKey: key,
            system: prompt.systemInstructions, prompt: prompt.userPrompt, fast: fast && config.fastLaneDisableThinking,
            history: turns, images: images, tools: grants)
        try Task.checkCancellation()

        let (node, script) = try runtime()
        let reqId = UUID().uuidString
        for attempt in 0..<2 {
            try Task.checkCancellation()
            let acquired: (worker: PiDaemonWorker, reused: Bool) = attempt == 0
                ? try await PiWorkerPool.shared.acquire(node: node, script: script)
                : (try PiDaemonWorker(nodeURL: node, scriptURL: script), false)
            if try await runDaemonAttempt(
                worker: acquired.worker,
                reused: acquired.reused,
                canRetry: attempt == 0,
                reqId: reqId,
                request: request,
                grants: grants,
                executeTool: executeTool,
                emit: emit
            ) {
                return
            }
        }
    }

    private static func runDaemonAttempt(
        worker: PiDaemonWorker,
        reused: Bool,
        canRetry: Bool,
        reqId: String,
        request: Request,
        grants: [Tool],
        executeTool: Execute?,
        emit: Emit
    ) async throws -> Bool {
        var workerHealthy = false
        var receivedEvent = false
        var shouldRetryEOF = false
        defer {
            let keepAlive = workerHealthy && !Task.isCancelled
            if !keepAlive { worker.terminate() }
            Task { await PiWorkerPool.shared.release(worker, healthy: keepAlive) }
        }

        do {
            try worker.writeLine(DaemonRequestEnvelope(reqId: reqId, type: "request", payload: request))
        } catch {
            if reused && canRetry && !Task.isCancelled {
                worker.terminate()
                return false
            }
            throw error
        }

        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let decoder = JSONDecoder()
            var hasText = false
            while let line = try await worker.readLine() {
                try Task.checkCancellation()
                if line.isEmpty { continue }
                receivedEvent = true
                let event = try decoder.decode(Event.self, from: Data(line.utf8))
                guard event.reqId == nil || event.reqId == reqId else {
                    throw ReasoningRouterError.providerUnavailable("Pi 会话响应失配。")
                }
                switch event.type {
                case "delta":
                    if let text = event.text, !text.isEmpty { hasText = true; emit(.textDelta(text)) }
                case "tool":
                    guard let name = event.name, let id = event.id, let args = event.args, let executeTool,
                          grants.contains(where: { $0.name == name }) else {
                        throw ReasoningRouterError.providerUnavailable("此工具未在本次资料范围内启用。")
                    }
                    let preview = String(decoding: try JSONEncoder().encode(args), as: UTF8.self)
                    emit(.toolStart(name: name, argsPreview: String(preview.prefix(120))))
                    let result = await executeTool(name, args)
                    try Task.checkCancellation()
                    emit(.toolEnd(name: name, resultPreview: String(result.contentText.prefix(200)), isError: result.isError))
                    try worker.writeLine(DaemonResponseEnvelope(
                        reqId: reqId,
                        type: "response",
                        payload: Response(id: id, text: String(result.contentText.prefix(6000)), error: result.isError)
                    ))
                case "done":
                    workerHealthy = true
                    guard hasText else { throw ReasoningRouterError.emptyResponse }
                    return
                case "error":
                    workerHealthy = true
                    throw ReasoningRouterError.providerUnavailable(event.text ?? "Pi 请求失败。")
                default:
                    throw ReasoningRouterError.providerUnavailable("Pi 返回了未知事件。")
                }
            }
            try Task.checkCancellation()
            if reused && canRetry && !receivedEvent {
                shouldRetryEOF = true
                return
            }
            throw ReasoningRouterError.providerUnavailable("Pi 未完成本轮请求，可能已超时。")
        } onCancel: {
            worker.terminate()
        }

        if shouldRetryEOF {
            worker.terminate()
            return false
        }
        return true
    }
}
