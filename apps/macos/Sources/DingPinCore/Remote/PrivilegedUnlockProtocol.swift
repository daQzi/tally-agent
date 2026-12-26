import Foundation

/// Pure, unit-testable framing, authorization, and binary-replacement helpers
/// shared by Tally Agent's embedded `SMAppService.daemon` lock-screen unlock service.
public enum PrivilegedUnlockProtocol {
    public static let plistName = "app.tally.desktop.unlock-daemon.plist"
    public static let daemonLabel = "app.tally.desktop.unlock-daemon"
    public static let daemonArgument = "--unlock-daemon"
    public static let socketDirectory = "/var/run/tally-agent"
    public static let socketPath = "/var/run/tally-agent/unlock.sock"
    public static let maxRequestBytes = 8 * 1024

    public enum Action: String, Codable, Equatable, Sendable {
        case ping
        case unlock
        case lock
        case wake
    }

    public struct Request: Codable, Equatable, Sendable {
        public let action: Action
        public let password: String?

        public init(action: Action, password: String? = nil) {
            self.action = action
            self.password = password
        }
    }

    public struct Response: Codable, Equatable, Sendable {
        public let ok: Bool
        public let reason: String
        public let version: String?

        public init(ok: Bool, reason: String, version: String? = nil) {
            self.ok = ok
            self.reason = reason
            self.version = version
        }
    }

    public struct BinaryIdentity: Equatable, Sendable {
        public let device: UInt64
        public let inode: UInt64
        public let bundleVersion: String?

        public init(device: UInt64, inode: UInt64, bundleVersion: String?) {
            self.device = device
            self.inode = inode
            self.bundleVersion = bundleVersion
        }
    }

    /// Encodes a single newline-delimited JSON request frame.
    public static func encodeRequestLine(_ request: Request) -> Data? {
        guard var data = try? JSONEncoder().encode(request) else { return nil }
        data.append(0x0A)
        return data
    }

    /// Decodes a newline-delimited JSON request frame while enforcing strict size bounds.
    public static func decodeRequestLine(_ line: Data) -> Request? {
        guard !line.isEmpty, line.count <= maxRequestBytes else { return nil }
        let trimmed = line.last == 0x0A ? line.dropLast() : line[...]
        guard !trimmed.isEmpty else { return nil }
        return try? JSONDecoder().decode(Request.self, from: Data(trimmed))
    }

    /// Encodes a single newline-delimited JSON response frame.
    public static func encodeResponseLine(_ response: Response) -> Data? {
        guard var data = try? JSONEncoder().encode(response) else { return nil }
        data.append(0x0A)
        return data
    }

    /// Decodes a newline-delimited JSON response frame.
    public static func decodeResponseLine(_ line: Data) -> Response? {
        guard !line.isEmpty, line.count <= maxRequestBytes else { return nil }
        let trimmed = line.last == 0x0A ? line.dropLast() : line[...]
        guard !trimmed.isEmpty else { return nil }
        return try? JSONDecoder().decode(Response.self, from: Data(trimmed))
    }

    /// Authorizes local IPC peers:
    /// - root (`uid == 0`) is always permitted
    /// - a non-root user must match the active graphical console user (rejecting background/switched-out users)
    public static func isAuthorizedPeerUID(
        _ peerUID: UInt32,
        consoleUID: UInt32,
        consoleUserName: String?
    ) -> Bool {
        if peerUID == 0 {
            return true
        }
        guard let name = consoleUserName, !name.isEmpty, name != "loginwindow" else {
            return false
        }
        return peerUID == consoleUID
    }

    /// Detects whether the app bundle binary on disk has been replaced (e.g. after Sparkle or DMG upgrade)
    /// and validates the replacement signature before signaling the running daemon to exit for launchd respawn.
    public static func shouldRespawnForReplacement(
        startup: BinaryIdentity,
        current: BinaryIdentity?,
        signatureValid: () -> Bool
    ) -> Bool {
        guard let current, current != startup else {
            return false
        }
        return signatureValid()
    }

    /// `SMAppService.daemon` requires the app bundle to reside under `/Applications/` for reliable approval.
    public static func isInstalledInApplications(bundlePath: String) -> Bool {
        let normalized = URL(fileURLWithPath: bundlePath).standardizedFileURL.path
        return normalized.hasPrefix("/Applications/")
    }
}
