import Foundation
#if canImport(CDingPinTransport)
import CDingPinTransport
#endif

public enum UpdateChannel: String, CaseIterable, Sendable {
    case stable
    case beta
}

public struct MobileUpdateRelease: Codable, Sendable, Equatable {
    public let tagName: String
    public let version: String
    public let releaseTitle: String
    public let htmlURL: String
    public let downloadURL: String
    public let assetName: String
    public let isPrerelease: Bool
    public let minimumVersion: String?

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case version
        case releaseTitle = "title"
        case htmlURL = "html_url"
        case downloadURL = "download_url"
        case assetName = "asset_name"
        case isPrerelease = "prerelease"
        case minimumVersion = "minimum_version"
    }
}

public enum MobileUpdateCheckState: Sendable, Equatable {
    case idle
    case checking
    case upToDate(currentVersion: String)
    case available(MobileUpdateRelease)
    case failed(String)
}

public enum AppUpdateService {
    public static var releasesPageURL: URL {
        URL(string: DingPinTransportBridge.managedNetworkEndpoints.releases_page_url)
            ?? URL(string: "https://github.com/daQzi/tally-agent/releases/")!
    }

    private struct CheckResult: Decodable {
        let release: MobileUpdateRelease?
        let error: String?
    }

    public static var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
    }

    public static func checkForUpdates(channel: UpdateChannel, forceRefresh: Bool = false) async -> MobileUpdateCheckState {
        let current = currentVersion
        return await Task.detached(priority: .utility) {
            #if canImport(CDingPinTransport)
            #if targetEnvironment(simulator)
            let platform = "ios_simulator"
            #else
            let platform = "ios"
            #endif
            #if arch(arm64)
            let arch = "arm64"
            #else
            let arch = "x64"
            #endif
            let request: [String: Any] = [
                "platform": platform, "arch": arch, "channel": channel.rawValue,
                "version": current, "manual": forceRefresh
            ]
            if let data = try? JSONSerialization.data(withJSONObject: request),
               let raw = String(decoding: data, as: UTF8.self).withCString({ openuu_check_app_update_json($0) }) {
                defer { openuu_free_string(raw) }
                if let result = try? JSONDecoder().decode(CheckResult.self, from: Data(String(cString: raw).utf8)),
                   result.error == nil, String(cString: raw) != "{}" {
                    if let release = result.release { return MobileUpdateCheckState.available(release) }
                    return .upToDate(currentVersion: current)
                }
            }
            #endif
            return MobileUpdateCheckState.failed("update.check_unavailable")
        }.value
    }

    public static func normalizeVersionTag(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") {
            s.removeFirst()
        }
        if let plusIdx = s.firstIndex(of: "+") {
            s = String(s[..<plusIdx])
        }
        return s
    }

    public static func compareSemVer(_ lhsRaw: String, _ rhsRaw: String) -> ComparisonResult {
        let lhs = parseSemVer(lhsRaw)
        let rhs = parseSemVer(rhsRaw)

        if lhs.major != rhs.major { return lhs.major < rhs.major ? .orderedAscending : .orderedDescending }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor ? .orderedAscending : .orderedDescending }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch ? .orderedAscending : .orderedDescending }

        switch (lhs.pre.isEmpty, rhs.pre.isEmpty) {
        case (true, true):
            return .orderedSame
        case (true, false):
            return .orderedDescending
        case (false, true):
            return .orderedAscending
        case (false, false):
            let count = min(lhs.pre.count, rhs.pre.count)
            for idx in 0..<count {
                let a = lhs.pre[idx]
                let b = rhs.pre[idx]
                if a == b { continue }
                switch (Int(a), Int(b)) {
                case (.some(let an), .some(let bn)):
                    return an < bn ? .orderedAscending : .orderedDescending
                case (.some, .none):
                    return .orderedAscending
                case (.none, .some):
                    return .orderedDescending
                case (.none, .none):
                    return a < b ? .orderedAscending : .orderedDescending
                }
            }
            if lhs.pre.count == rhs.pre.count { return .orderedSame }
            return lhs.pre.count < rhs.pre.count ? .orderedAscending : .orderedDescending
        }
    }

    private struct SemVer {
        let major: Int
        let minor: Int
        let patch: Int
        let pre: [String]
    }

    private static func parseSemVer(_ raw: String) -> SemVer {
        var clean = normalizeVersionTag(raw)
        var pre: [String] = []
        if let hyphen = clean.firstIndex(of: "-") {
            let suffix = String(clean[clean.index(after: hyphen)...])
            pre = suffix.split(separator: ".").map(String.init).filter { !$0.isEmpty }
            clean = String(clean[..<hyphen])
        }
        let parts = clean.split(separator: ".").map(String.init)
        return SemVer(
            major: parts.indices.contains(0) ? (Int(parts[0]) ?? 0) : 0,
            minor: parts.indices.contains(1) ? (Int(parts[1]) ?? 0) : 0,
            patch: parts.indices.contains(2) ? (Int(parts[2]) ?? 0) : 0,
            pre: pre
        )
    }
}
