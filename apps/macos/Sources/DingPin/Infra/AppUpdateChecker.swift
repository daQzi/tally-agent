import COpenUUCore
import DingPinCore
import Foundation
import Sparkle

@MainActor
public final class SparkleUpdaterCoordinator: NSObject, SPUUpdaterDelegate {
    private var controller: SPUStandardUpdaterController?
    private var feedURL: String?

    public func feedURLString(for updater: SPUUpdater) -> String? {
        feedURL
    }

    // Tally chooses the platform release. Sparkle verifies, installs, and relaunches it.
    public func install(from feedURL: String) -> Bool {
        let configuredFeedHost = (Bundle.main.infoDictionary?["SUFeedURL"] as? String)
            .flatMap { URL(string: $0)?.host }
        guard Bundle.main.bundlePath.hasSuffix(".app"),
              let url = URL(string: feedURL), url.scheme == "https",
              url.user == nil, url.password == nil, url.port == nil,
              url.lastPathComponent == "appcast.xml",
              (url.host == "github.com" && url.path.hasPrefix("/daQzi/tally-agent/releases/"))
                || (configuredFeedHost != nil && url.host == configuredFeedHost && url.path.contains("/releases/")),
              let publicKey = Bundle.main.infoDictionary?["SUPublicEDKey"] as? String,
              !publicKey.isEmpty else { return false }
        self.feedURL = feedURL
        if controller == nil {
            let updater = SPUStandardUpdaterController(
                startingUpdater: false,
                updaterDelegate: self,
                userDriverDelegate: nil
            )
            controller = updater
            updater.updater.automaticallyChecksForUpdates = false
            updater.startUpdater()
        }
        guard let controller, controller.updater.canCheckForUpdates else { return false }
        controller.checkForUpdates(nil)
        return true
    }
}

public struct MacUpdateRelease: Codable, Sendable, Equatable {
    public let shortVersion: String
    public let title: String
    public let releaseNotes: String
    public let sparkleFeedURL: String
    public let minimumVersion: String?

    enum CodingKeys: String, CodingKey {
        case shortVersion = "version"
        case title
        case releaseNotes = "notes"
        case sparkleFeedURL = "sparkle_feed_url"
        case minimumVersion = "minimum_version"
    }
}

public enum UpdateCheckOutcome: Sendable, Equatable {
    case upToDate(currentVersion: String)
    case updateAvailable(MacUpdateRelease)
    case failed(String)
}

public enum AppUpdateChecker {
    private struct CheckResult: Decodable {
        let release: MacUpdateRelease?
        let error: String?
    }

    public static var currentVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0.0"
    }

    public static func checkForUpdates(channel: String, manual: Bool) async -> UpdateCheckOutcome {
        let current = currentVersion
        let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
            .flatMap(UInt64.init) ?? 0
        let system = ProcessInfo.processInfo.operatingSystemVersion
        let systemVersion = "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"
        return await Task.detached(priority: .utility) {
            #if arch(arm64)
            let arch = "arm64"
            #else
            let arch = "x64"
            #endif
            let request: [String: Any] = [
                "platform": "macos", "arch": arch, "channel": channel, "version": current,
                "build": build, "system_version": systemVersion, "manual": manual
            ]
            guard let data = try? JSONSerialization.data(withJSONObject: request),
                  let raw = String(decoding: data, as: UTF8.self)
                    .withCString({ openuu_check_app_update_json($0) }) else {
                return UpdateCheckOutcome.failed("update.check_unavailable")
            }
            defer { openuu_free_string(raw) }
            guard let result = try? JSONDecoder().decode(CheckResult.self, from: Data(String(cString: raw).utf8)),
                  result.error == nil else {
                return .failed("update.check_unavailable")
            }
            if let release = result.release { return .updateAvailable(release) }
            return .upToDate(currentVersion: current)
        }.value
    }
}
