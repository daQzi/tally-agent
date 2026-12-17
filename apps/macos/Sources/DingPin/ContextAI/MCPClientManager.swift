import DingPinCore
import Foundation

public enum MCPClientError: Error, LocalizedError, Sendable {
    case invalidServerConfig(String)
    case processLaunchFailed(String)
    case rpcTimeout(String)
    case rpcError(String)
    case serverNotFound(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidServerConfig(msg): return "MCP 配置无效：\(msg)"
        case let .processLaunchFailed(msg): return "启动 MCP 进程失败：\(msg)"
        case let .rpcTimeout(msg): return "MCP 请求超时：\(msg)"
        case let .rpcError(msg): return "MCP 返回错误：\(msg)"
        case let .serverNotFound(name): return "未找到 MCP Server「\(name)」"
        }
    }
}

/// 单个 Stdio MCP Server 的持久化 JSON-RPC 2.0 通信会话
private actor StdioMCPTransport {
    private let config: MCPServerConfig
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var buffer = Data()
    private var nextRequestID: Int = 1
    private var pending: [Int: CheckedContinuation<[String: JSONValue], Error>] = [:]
    private var isInitialized = false

    init(config: MCPServerConfig) {
        self.config = config
    }

    func ensureStartedAndListTools() async throws -> [MCPToolDefinition] {
        if !isInitialized || process?.isRunning != true {
            try startProcess()
            try await performInitializeHandshake()
            isInitialized = true
        }
        return try await fetchTools()
    }

    func callTool(name: String, arguments: [String: JSONValue]) async throws -> MCPToolCallResult {
        if !isInitialized || process?.isRunning != true {
            try startProcess()
            try await performInitializeHandshake()
            isInitialized = true
        }
        let start = Date()
        let resp = try await sendRequest(
            method: "tools/call",
            params: [
                "name": .string(name),
                "arguments": .object(arguments)
            ]
        )
        let elapsed = Int(Date().timeIntervalSince(start) * 1000)
        return Self.parseToolCallResult(serverName: config.name, toolName: name, response: resp, durationMs: elapsed)
    }

    func shutdown() {
        let currentPending = pending
        pending.removeAll()
        for (_, cont) in currentPending {
            cont.resume(throwing: CancellationError())
        }
        if let proc = process, proc.isRunning {
            proc.terminate()
        }
        process = nil
        stdinHandle = nil
        isInitialized = false
        buffer.removeAll(keepingCapacity: false)
    }

    private func startProcess() throws {
        shutdown()
        guard let rawCmd = config.command?.trimmingCharacters(in: .whitespacesAndNewlines), !rawCmd.isEmpty else {
            throw MCPClientError.invalidServerConfig("Stdio Server「\(config.name)」缺少 command 字段。")
        }
        let resolvedExec = Self.resolveExecutable(rawCmd) ?? rawCmd

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: resolvedExec)
        proc.arguments = config.args

        var env = ProcessInfo.processInfo.environment
        let extraPath = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(NSHomeDirectory())/.local/bin",
            "\(NSHomeDirectory())/.npm-global/bin"
        ].joined(separator: ":")
        env["PATH"] = "\(extraPath):\(env["PATH"] ?? "/usr/bin:/bin")"
        for (k, v) in config.env {
            env[k] = v
        }
        proc.environment = env

        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty, let self else { return }
            Task { await self.ingestStdout(chunk) }
        }
        proc.terminationHandler = { [weak self] _ in
            outPipe.fileHandleForReading.readabilityHandler = nil
            guard let self else { return }
            Task { await self.handleTermination() }
        }

        do {
            try proc.run()
        } catch {
            throw MCPClientError.processLaunchFailed("\(rawCmd): \(error.localizedDescription)")
        }
        self.process = proc
        self.stdinHandle = inPipe.fileHandleForWriting
    }

    private func performInitializeHandshake() async throws {
        _ = try await sendRequest(
            method: "initialize",
            params: [
                "protocolVersion": .string("2024-11-05"),
                "capabilities": .object([:]),
                "clientInfo": .object([
                    "name": .string("Tally"),
                    "version": .string("1.1.0")
                ])
            ]
        )
        try sendNotification(method: "notifications/initialized")
    }

    private func fetchTools() async throws -> [MCPToolDefinition] {
        let resp = try await sendRequest(method: "tools/list", params: [:])
        guard case let .object(result)? = resp["result"],
              case let .array(toolArray)? = result["tools"]
        else {
            return []
        }
        return toolArray.compactMap { item -> MCPToolDefinition? in
            guard case let .object(dict) = item,
                  case let .string(name)? = dict["name"]
            else { return nil }
            let desc: String = if case let .string(d)? = dict["description"] { d } else { "" }
            let schema: [String: JSONValue] = if case let .object(s)? = dict["inputSchema"] { s } else { [:] }
            return MCPToolDefinition(
                serverName: config.name,
                toolName: name,
                description: desc,
                inputSchema: schema, annotations: dict["annotations"]
            )
        }
    }

    private func sendNotification(method: String) throws {
        guard let stdinHandle else {
            throw MCPClientError.processLaunchFailed("MCP 进程输入通道已关闭")
        }
        let msg: [String: Any] = [
            "jsonrpc": "2.0",
            "method": method
        ]
        var data = try JSONSerialization.data(withJSONObject: msg)
        data.append(0x0A)
        try stdinHandle.write(contentsOf: data)
    }

    private func sendRequest(method: String, params: [String: JSONValue], timeoutSeconds: Double = 10.0) async throws -> [String: JSONValue] {
        guard let stdinHandle else {
            throw MCPClientError.processLaunchFailed("MCP 进程尚未就绪")
        }
        let reqID = nextRequestID
        nextRequestID += 1

        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": reqID,
            "method": method,
            "params": JSONValue.object(params).foundationObject
        ]
        var mutableData = try JSONSerialization.data(withJSONObject: payload)
        mutableData.append(0x0A)
        let lineData = mutableData
        let handle = stdinHandle

        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeoutSeconds))
            guard !Task.isCancelled else { return }
            await self?.failPending(id: reqID, error: MCPClientError.rpcTimeout("\(method)"))
        }
        defer { timeoutTask.cancel() }

        return try await withCheckedThrowingContinuation { cont in
            self.pending[reqID] = cont
            do {
                try handle.write(contentsOf: lineData)
            } catch {
                if let removed = self.pending.removeValue(forKey: reqID) {
                    removed.resume(throwing: error)
                }
            }
        }
    }

    private func failPending(id: Int, error: Error) {
        if let cont = pending.removeValue(forKey: id) {
            cont.resume(throwing: error)
        }
    }

    private func ingestStdout(_ data: Data) {
        buffer.append(data)
        while let newlineIndex = buffer.firstIndex(of: 0x0A) {
            let lineData = Data(buffer[..<newlineIndex])
            buffer.removeSubrange(...newlineIndex)
            guard !lineData.isEmpty,
                  let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any]
            else { continue }

            let parsed = obj.mapValues { JSONValue.from(foundation: $0) }
            if let num = obj["id"] as? Int, let cont = pending.removeValue(forKey: num) {
                if case let .object(errObj)? = parsed["error"] {
                    let msg: String = if case let .string(m)? = errObj["message"] { m } else { "JSON-RPC Error" }
                    cont.resume(throwing: MCPClientError.rpcError(msg))
                } else {
                    cont.resume(returning: parsed)
                }
            }
        }
    }

    private func handleTermination() {
        isInitialized = false
        let currentPending = pending
        pending.removeAll()
        for (_, cont) in currentPending {
            cont.resume(throwing: MCPClientError.processLaunchFailed("MCP Server「\(config.name)」已退出。"))
        }
    }

    static func parseToolCallResult(
        serverName: String,
        toolName: String,
        response: [String: JSONValue],
        durationMs: Int
    ) -> MCPToolCallResult {
        guard case let .object(result)? = response["result"] else {
            return MCPToolCallResult(
                serverName: serverName,
                toolName: toolName,
                contentText: String(describing: response),
                isError: true,
                durationMs: durationMs
            )
        }
        let isErr: Bool = if case let .bool(b)? = result["isError"] { b } else { false }
        var textParts: [String] = []
        if case let .array(items)? = result["content"] {
            for item in items {
                if case let .object(obj) = item, case let .string(txt)? = obj["text"] {
                    textParts.append(txt)
                } else {
                    textParts.append(String(describing: item.foundationObject))
                }
            }
        }
        let joined = textParts.joined(separator: "\n")
        return MCPToolCallResult(
            serverName: serverName,
            toolName: toolName,
            contentText: joined.isEmpty ? "（工具执行完成，无文本输出）" : joined,
            isError: isErr,
            durationMs: durationMs
        )
    }

    private static func resolveExecutable(_ command: String) -> String? {
        if command.contains("/") {
            let expanded = (command as NSString).expandingTildeInPath
            return FileManager.default.isExecutableFile(atPath: expanded) ? expanded : nil
        }
        var searchDirs = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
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

/// 单个 Streamable HTTP MCP Server 客户端
private actor HttpMCPTransport {
    private let config: MCPServerConfig
    private var sessionID: String?
    private var nextID: Int = 1

    init(config: MCPServerConfig) {
        self.config = config
    }

    func fetchTools() async throws -> [MCPToolDefinition] {
        _ = try? await postRPC(
            method: "initialize",
            params: [
                "protocolVersion": .string("2024-11-05"),
                "capabilities": .object([:]),
                "clientInfo": .object(["name": .string("Tally"), "version": .string("1.1.0")])
            ]
        )
        let resp = try await postRPC(method: "tools/list", params: [:])
        guard case let .object(result)? = resp["result"],
              case let .array(toolArray)? = result["tools"]
        else { return [] }
        return toolArray.compactMap { item -> MCPToolDefinition? in
            guard case let .object(dict) = item,
                  case let .string(name)? = dict["name"]
            else { return nil }
            let desc: String = if case let .string(d)? = dict["description"] { d } else { "" }
            let schema: [String: JSONValue] = if case let .object(s)? = dict["inputSchema"] { s } else { [:] }
            return MCPToolDefinition(serverName: config.name, toolName: name, description: desc, inputSchema: schema, annotations: dict["annotations"])
        }
    }

    func callTool(name: String, arguments: [String: JSONValue]) async throws -> MCPToolCallResult {
        let start = Date()
        let resp = try await postRPC(
            method: "tools/call",
            params: [
                "name": .string(name),
                "arguments": .object(arguments)
            ]
        )
        let elapsed = Int(Date().timeIntervalSince(start) * 1000)
        return StdioMCPTransport.parseToolCallResult(serverName: config.name, toolName: name, response: resp, durationMs: elapsed)
    }

    private func postRPC(method: String, params: [String: JSONValue]) async throws -> [String: JSONValue] {
        guard let rawURL = config.url?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: rawURL)
        else {
            throw MCPClientError.invalidServerConfig("HTTP Server「\(config.name)」缺少合法 url。")
        }
        let reqID = nextID
        nextID += 1

        let bodyObj: [String: Any] = [
            "jsonrpc": "2.0",
            "id": reqID,
            "method": method,
            "params": JSONValue.object(params).foundationObject
        ]

        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if let sessionID {
            request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id")
        }
        for (k, v) in config.headers {
            request.setValue(v, forHTTPHeaderField: k)
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: bodyObj)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw MCPClientError.rpcError("未收到有效的 HTTP 响应")
        }
        if let newSid = http.value(forHTTPHeaderField: "Mcp-Session-Id"), !newSid.isEmpty {
            sessionID = newSid
        }
        guard (200..<300).contains(http.statusCode) else {
            let errText = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw MCPClientError.rpcError("HTTP \(http.statusCode): \(String(errText.prefix(240)))")
        }

        // 兼容直接 JSON 响应与 Streamable HTTP SSE 响应
        if let direct = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return direct.mapValues { JSONValue.from(foundation: $0) }
        }
        if let rawText = String(data: data, encoding: .utf8) {
            for line in rawText.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard trimmed.hasPrefix("data:") else { continue }
                let jsonStr = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if let lineData = jsonStr.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] {
                    return obj.mapValues { JSONValue.from(foundation: $0) }
                }
            }
        }
        throw MCPClientError.rpcError("无法解析 MCP HTTP 响应")
    }
}

/// DingPin 原生 MCP 客户端管理器（读取 `~/.dingpin/mcp_servers.json` 并统一调度 Stdio + Streamable HTTP Server）
@MainActor
@Observable
public final class MCPClientManager {
    public private(set) var configs: [MCPServerConfig] = []
    public private(set) var statuses: [MCPServerRuntimeStatus] = []
    public private(set) var discoveredTools: [MCPToolDefinition] = []
    public private(set) var isRefreshing: Bool = false
    public var configURL: URL

    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var discoveredConfigs: [MCPServerConfig]?
    private var stdioTransports: [String: StdioMCPTransport] = [:]
    private var httpTransports: [String: HttpMCPTransport] = [:]

    public init(configURL: URL? = nil) {
        self.configURL = configURL ?? MCPConfigStore.defaultConfigURL()
        loadConfigOnly()
    }

    public func updateConfigPath(_ path: String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = trimmed.isEmpty
            ? MCPConfigStore.defaultConfigURL()
            : URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath, isDirectory: false)
        if resolved != configURL {
            configURL = resolved
        }
    }

    public func loadConfigOnly() {
        configs = (try? MCPConfigStore.loadServers(from: configURL)) ?? []
        if configs != discoveredConfigs { rebuildStatusesSkeleton() }
    }

    public func prepareForAgent() async {
        if refreshTask != nil || configs != discoveredConfigs { await refreshAll() }
    }

    public func refreshAll() async {
        if let refreshTask {
            await refreshTask.value
            return
        }
        isRefreshing = true
        let task = Task { @MainActor in
            await discoverTools()
            isRefreshing = false
            refreshTask = nil
        }
        refreshTask = task
        await task.value
    }

    private func discoverTools() async {
        configs = (try? MCPConfigStore.loadServers(from: configURL)) ?? configs
        let requested = configs
        let activeNames = Set(requested.map(\.name))

        // 清理已移除或已禁用的旧连接
        for (name, transport) in stdioTransports where !activeNames.contains(name) {
            await transport.shutdown()
            stdioTransports.removeValue(forKey: name)
        }
        for name in httpTransports.keys where !activeNames.contains(name) {
            httpTransports.removeValue(forKey: name)
        }

        var nextStatuses: [MCPServerRuntimeStatus] = []
        var nextTools: [MCPToolDefinition] = []

        for cfg in requested {
            if Task.isCancelled { return }
            if !cfg.isEnabled {
                if let st = stdioTransports.removeValue(forKey: cfg.name) {
                    await st.shutdown()
                }
                httpTransports.removeValue(forKey: cfg.name)
                nextStatuses.append(MCPServerRuntimeStatus(serverName: cfg.name, state: .disabled))
                continue
            }

            do {
                let tools: [MCPToolDefinition]
                switch cfg.transport {
                case .stdio:
                    let transport = stdioTransports[cfg.name] ?? StdioMCPTransport(config: cfg)
                    stdioTransports[cfg.name] = transport
                    tools = try await transport.ensureStartedAndListTools()
                case .http:
                    let transport = httpTransports[cfg.name] ?? HttpMCPTransport(config: cfg)
                    httpTransports[cfg.name] = transport
                    tools = try await transport.fetchTools()
                }
                nextTools.append(contentsOf: tools)
                nextStatuses.append(
                    MCPServerRuntimeStatus(
                        serverName: cfg.name,
                        state: .connected,
                        toolCount: tools.count,
                        toolNames: tools.map(\.toolName)
                    )
                )
            } catch {
                nextStatuses.append(
                    MCPServerRuntimeStatus(
                        serverName: cfg.name,
                        state: .error,
                        lastError: error.localizedDescription
                    )
                )
            }
        }

        guard !Task.isCancelled else { return }
        discoveredConfigs = requested
        statuses = nextStatuses
        discoveredTools = nextTools
    }

    public func listEnabledTools() -> [MCPToolDefinition] {
        discoveredTools
    }

    func callWorkspaceTool(_ name: String, arguments: [String: JSONValue], files: WorkspaceFiles) async -> MCPToolCallResult {
        if let tool = files.tools.first(where: { $0.qualifiedName == name }) {
            let lookup = Task.detached(priority: .userInitiated) { files.lookup(tool.toolName, args: arguments) }
            return await withTaskCancellationHandler { await lookup.value } onCancel: { lookup.cancel() }
        }
        return await callTool(qualifiedName: name, arguments: arguments)
    }

    public func callTool(qualifiedName: String, arguments: [String: JSONValue]) async -> MCPToolCallResult {
        guard let tool = discoveredTools.first(where: { $0.qualifiedName == qualifiedName }) else {
            return MCPToolCallResult(
                serverName: "unknown",
                toolName: qualifiedName,
                contentText: "未找到已连接的 MCP 工具：\(qualifiedName)",
                isError: true
            )
        }
        guard let cfg = configs.first(where: { $0.name == tool.serverName && $0.isEnabled }) else {
            return MCPToolCallResult(
                serverName: tool.serverName,
                toolName: tool.toolName,
                contentText: "MCP Server「\(tool.serverName)」当前未启用。",
                isError: true
            )
        }

        do {
            switch cfg.transport {
            case .stdio:
                let transport = stdioTransports[cfg.name] ?? StdioMCPTransport(config: cfg)
                stdioTransports[cfg.name] = transport
                return try await transport.callTool(name: tool.toolName, arguments: arguments)
            case .http:
                let transport = httpTransports[cfg.name] ?? HttpMCPTransport(config: cfg)
                httpTransports[cfg.name] = transport
                return try await transport.callTool(name: tool.toolName, arguments: arguments)
            }
        } catch {
            return MCPToolCallResult(
                serverName: tool.serverName,
                toolName: tool.toolName,
                contentText: "调用失败：\(error.localizedDescription)",
                isError: true
            )
        }
    }

    public func setServerEnabled(name: String, enabled: Bool) {
        guard let idx = configs.firstIndex(where: { $0.name == name }) else { return }
        configs[idx].isEnabled = enabled
        try? MCPConfigStore.saveServers(configs, to: configURL)
        Task { await refreshAll() }
    }

    public func addOrUpdateServer(_ config: MCPServerConfig) {
        if let idx = configs.firstIndex(where: { $0.name == config.name }) {
            configs[idx] = config
        } else {
            configs.append(config)
            configs.sort { $0.name < $1.name }
        }
        try? MCPConfigStore.saveServers(configs, to: configURL)
        Task { await refreshAll() }
    }

    public func removeServer(name: String) {
        configs.removeAll { $0.name == name }
        discoveredTools.removeAll { $0.serverName == name }
        statuses.removeAll { $0.serverName == name }
        try? MCPConfigStore.saveServers(configs, to: configURL)
        Task {
            if let st = stdioTransports.removeValue(forKey: name) {
                await st.shutdown()
            }
            httpTransports.removeValue(forKey: name)
        }
    }

    public func importFromJSONText(_ rawJSON: String) throws -> Int {
        guard let data = rawJSON.data(using: .utf8) else {
            throw MCPClientError.invalidServerConfig("JSON 编码无效")
        }
        let merged = try MCPConfigStore.mergeImportedJSON(data, into: configs)
        let addedCount = merged.count
        configs = merged
        try MCPConfigStore.saveServers(configs, to: configURL)
        Task { await refreshAll() }
        return addedCount
    }

    public func shutdownAll() async {
        refreshTask?.cancel()
        await refreshTask?.value
        discoveredConfigs = nil
        discoveredTools.removeAll()
        for transport in stdioTransports.values {
            await transport.shutdown()
        }
        stdioTransports.removeAll()
        httpTransports.removeAll()
    }

    private func rebuildStatusesSkeleton() {
        statuses = configs.map { cfg in
            MCPServerRuntimeStatus(
                serverName: cfg.name,
                state: cfg.isEnabled ? .idle : .disabled
            )
        }
    }
}
