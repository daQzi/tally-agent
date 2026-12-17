import Foundation

/// Swift 6 `Sendable` 的通用 JSON 值，用于无警告编解码 MCP Tool Schema 与结果
public enum JSONValue: Codable, Sendable, Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? container.decode(Double.self) {
            self = .number(n)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let arr = try? container.decode([JSONValue].self) {
            self = .array(arr)
        } else if let obj = try? container.decode([String: JSONValue].self) {
            self = .object(obj)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case let .bool(b):
            try container.encode(b)
        case let .number(n):
            try container.encode(n)
        case let .string(s):
            try container.encode(s)
        case let .array(arr):
            try container.encode(arr)
        case let .object(obj):
            try container.encode(obj)
        }
    }

    public var foundationObject: Any {
        switch self {
        case .null: return NSNull()
        case let .bool(b): return b
        case let .number(n): return n
        case let .string(s): return s
        case let .array(arr): return arr.map(\.foundationObject)
        case let .object(obj): return obj.mapValues(\.foundationObject)
        }
    }

    public static func from(foundation: Any) -> JSONValue {
        switch foundation {
        case is NSNull:
            return .null
        case let num as NSNumber:
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return .bool(num.boolValue)
            }
            return .number(num.doubleValue)
        case let str as String:
            return .string(str)
        case let arr as [Any]:
            return .array(arr.map { from(foundation: $0) })
        case let dict as [String: Any]:
            return .object(dict.mapValues { from(foundation: $0) })
        default:
            return .string(String(describing: foundation))
        }
    }
}

public enum MCPTransportKind: String, Codable, Sendable, Equatable {
    case stdio
    case http
}

public struct MCPServerConfig: Codable, Sendable, Equatable, Identifiable {
    public var id: String { name }
    public var name: String
    public var transport: MCPTransportKind
    public var command: String?
    public var args: [String]
    public var env: [String: String]
    public var url: String?
    public var headers: [String: String]
    public var isEnabled: Bool

    public init(
        name: String,
        transport: MCPTransportKind,
        command: String? = nil,
        args: [String] = [],
        env: [String: String] = [:],
        url: String? = nil,
        headers: [String: String] = [:],
        isEnabled: Bool = true
    ) {
        self.name = name
        self.transport = transport
        self.command = command
        self.args = args
        self.env = env
        self.url = url
        self.headers = headers
        self.isEnabled = isEnabled
    }
}

public struct MCPToolDefinition: Codable, Sendable, Equatable, Identifiable {
    public var id: String { qualifiedName }
    public var serverName: String
    public var toolName: String
    public var description: String
    public var inputSchema: [String: JSONValue]
    public var readOnlyHint: Bool?

    public var qualifiedName: String {
        let cleanServer = Self.sanitizeIdentifier(serverName)
        let cleanTool = Self.sanitizeIdentifier(toolName)
        return "mcp__\(cleanServer)__\(cleanTool)"
    }

    public init(
        serverName: String,
        toolName: String,
        description: String,
        inputSchema: [String: JSONValue] = [:],
        annotations: JSONValue? = nil
    ) {
        self.serverName = serverName
        self.toolName = toolName
        self.description = description
        self.inputSchema = inputSchema
        if case let .object(values) = annotations, case let .bool(readOnly) = values["readOnlyHint"] {
            readOnlyHint = readOnly
        }
    }

    private static func sanitizeIdentifier(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        let mapped = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        return String(mapped)
    }
}

public struct MCPToolCallResult: Codable, Sendable, Equatable {
    public var serverName: String
    public var toolName: String
    public var contentText: String
    public var isError: Bool
    public var durationMs: Int

    public init(
        serverName: String,
        toolName: String,
        contentText: String,
        isError: Bool = false,
        durationMs: Int = 0
    ) {
        self.serverName = serverName
        self.toolName = toolName
        self.contentText = contentText
        self.isError = isError
        self.durationMs = durationMs
    }
}

public enum MCPConnectionState: String, Codable, Sendable, Equatable {
    case disabled
    case idle
    case connecting
    case connected
    case error
}

public struct MCPServerRuntimeStatus: Codable, Sendable, Equatable, Identifiable {
    public var id: String { serverName }
    public var serverName: String
    public var state: MCPConnectionState
    public var toolCount: Int
    public var toolNames: [String]
    public var lastError: String?

    public init(
        serverName: String,
        state: MCPConnectionState,
        toolCount: Int = 0,
        toolNames: [String] = [],
        lastError: String? = nil
    ) {
        self.serverName = serverName
        self.state = state
        self.toolCount = toolCount
        self.toolNames = toolNames
        self.lastError = lastError
    }
}

/// 标准 `mcpServers` 配置文件读写器（兼容 `~/.dingpin/mcp_servers.json` 与 Claude/Cursor/Pi 导出的 `mcpServers` 结构）
public enum MCPConfigStore {
    public static func defaultConfigURL(homeDirectory: String = NSHomeDirectory()) -> URL {
        URL(fileURLWithPath: homeDirectory, isDirectory: true)
            .appendingPathComponent(".dingpin", isDirectory: true)
            .appendingPathComponent("mcp_servers.json", isDirectory: false)
    }

    private struct RawServerEntry: Codable {
        var type: String?
        var command: String?
        var args: [String]?
        var env: [String: String]?
        var url: String?
        var headers: [String: String]?
        var disabled: Bool?
        var enabled: Bool?
    }

    private struct RawConfigFile: Codable {
        var mcpServers: [String: RawServerEntry]?
    }

    public static func loadServers(from url: URL) throws -> [MCPServerConfig] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let data = try Data(contentsOf: url)
        return try decodeServers(from: data)
    }

    public static func decodeServers(from data: Data) throws -> [MCPServerConfig] {
        let raw = try JSONDecoder().decode(RawConfigFile.self, from: data)
        let dict = raw.mcpServers ?? [:]
        return dict.keys.sorted().compactMap { name in
            guard let entry = dict[name] else { return nil }
            let transport: MCPTransportKind = {
                if let url = entry.url?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty {
                    return .http
                }
                if entry.type?.lowercased() == "http" || entry.type?.lowercased() == "streamable_http" {
                    return .http
                }
                return .stdio
            }()
            let isEnabled = entry.enabled ?? !(entry.disabled ?? false)
            return MCPServerConfig(
                name: name,
                transport: transport,
                command: entry.command,
                args: entry.args ?? [],
                env: entry.env ?? [:],
                url: entry.url,
                headers: entry.headers ?? [:],
                isEnabled: isEnabled
            )
        }
    }

    public static func encodeServers(_ servers: [MCPServerConfig]) throws -> Data {
        var map: [String: RawServerEntry] = [:]
        for srv in servers {
            map[srv.name] = RawServerEntry(
                type: srv.transport == .http ? "http" : "stdio",
                command: srv.command,
                args: srv.args.isEmpty ? nil : srv.args,
                env: srv.env.isEmpty ? nil : srv.env,
                url: srv.url,
                headers: srv.headers.isEmpty ? nil : srv.headers,
                disabled: srv.isEnabled ? nil : true,
                enabled: srv.isEnabled ? true : false
            )
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(RawConfigFile(mcpServers: map))
    }

    public static func saveServers(_ servers: [MCPServerConfig], to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try encodeServers(servers)
        try data.write(to: url, options: .atomic)
    }

    /// 将导入的 Claude/Cursor/Pi JSON 与现有配置合并（同名按新配置覆盖）
    public static func mergeImportedJSON(_ data: Data, into existing: [MCPServerConfig]) throws -> [MCPServerConfig] {
        let imported = try decodeServers(from: data)
        var byName = Dictionary(uniqueKeysWithValues: existing.map { ($0.name, $0) })
        for srv in imported {
            byName[srv.name] = srv
        }
        return byName.keys.sorted().compactMap { byName[$0] }
    }
}
