import AppKit
import Foundation
import ServiceManagement
import TallySharedCore

public enum LoginItemStatus: Equatable, Sendable {
    case enabled
    case requiresApproval
    case launchAgentFallback
    case disabled
}

public final class LoginItemManager {
    public static let launchAgentLabel = LaunchAgentPlistBuilder.launchAgentLabel

    private let launchAgentsDirectory: URL?
    private let bundleURL: URL

    public init(
        launchAgentsDirectory: URL? = nil,
        bundleURL: URL = Bundle.main.bundleURL
    ) {
        self.launchAgentsDirectory = launchAgentsDirectory
        self.bundleURL = bundleURL
    }

    public var status: LoginItemStatus {
        if hasLaunchAgentFallback {
            return .launchAgentFallback
        }
        guard bundleURL.pathExtension == "app" else {
            return .disabled
        }
        switch SMAppService.mainApp.status {
        case .enabled:
            return .enabled
        case .requiresApproval:
            return .requiresApproval
        case .notRegistered, .notFound:
            return .disabled
        @unknown default:
            return .disabled
        }
    }

    public var isEnabled: Bool {
        switch status {
        case .enabled, .requiresApproval, .launchAgentFallback:
            return true
        case .disabled:
            return false
        }
    }

    public func setEnabled(_ enabled: Bool) throws {
        if enabled {
            if bundleURL.pathExtension == "app" {
                do {
                    try SMAppService.mainApp.register()
                    if SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval {
                        removeLaunchAgentPlistIfExists()
                        return
                    }
                } catch {
                    if SMAppService.mainApp.status == .requiresApproval {
                        removeLaunchAgentPlistIfExists()
                        return
                    }
                    // Fall through to LaunchAgents plist fallback when SMAppService rejects registration
                }
            }
            try writeLaunchAgentPlist()
        } else {
            var registerError: Error?
            if bundleURL.pathExtension == "app" {
                do {
                    try SMAppService.mainApp.unregister()
                } catch {
                    if SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval {
                        registerError = error
                    }
                }
            }
            removeLaunchAgentPlistIfExists()
            if let registerError {
                throw registerError
            }
        }
    }

    public func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    public func plistURL() -> URL {
        let dir = launchAgentsDirectory ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
        return dir.appendingPathComponent("\(Self.launchAgentLabel).plist", isDirectory: false)
    }

    public static func resolvedExecutablePath(
        bundle: Bundle = .main,
        bundleURL: URL = Bundle.main.bundleURL
    ) -> String? {
        if let exe = bundle.executableURL?.path, FileManager.default.isExecutableFile(atPath: exe) {
            return exe
        }
        let macOSExe = bundleURL.appendingPathComponent("Contents/MacOS/Tally").path
        if FileManager.default.isExecutableFile(atPath: macOSExe) {
            return macOSExe
        }
        return ProcessInfo.processInfo.arguments.first
    }

    public static func makeLaunchAgentPlist(
        executablePath: String,
        label: String = launchAgentLabel
    ) -> Data? {
        LaunchAgentPlistBuilder.makePlistData(executablePath: executablePath, label: label)
    }

    private var hasLaunchAgentFallback: Bool {
        FileManager.default.fileExists(atPath: plistURL().path)
    }

    private func writeLaunchAgentPlist() throws {
        guard let exe = Self.resolvedExecutablePath(bundleURL: bundleURL), !exe.isEmpty else {
            throw NSError(
                domain: "app.tally.autostart",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Unable to resolve Tally executable path"]
            )
        }
        guard let data = Self.makeLaunchAgentPlist(executablePath: exe, label: Self.launchAgentLabel) else {
            throw NSError(
                domain: "app.tally.autostart",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Failed to serialize LaunchAgent plist"]
            )
        }
        let targetURL = plistURL()
        try FileManager.default.createDirectory(
            at: targetURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: targetURL, options: .atomic)
    }

    private func removeLaunchAgentPlistIfExists() {
        let targetURL = plistURL()
        if FileManager.default.fileExists(atPath: targetURL.path) {
            try? FileManager.default.removeItem(at: targetURL)
        }
    }
}
