import Foundation

public enum DingPinLinkConstants {
    public static let defaultPort: Int = 39481
    public static let fullDesktopBundleID = "__openuu_full_desktop__"
    public static let fullDesktopWindowID: UInt32 = 0x7FFF_FF00
}

public enum MacModifiers {
    public static let shift: UInt32 = 1
    public static let control: UInt32 = 2
    public static let option: UInt32 = 4
    public static let command: UInt32 = 8
}

public enum MacKeyCodes {
    public static let a: UInt32 = 0
    public static let s: UInt32 = 1
    public static let d: UInt32 = 2
    public static let f: UInt32 = 3
    public static let h: UInt32 = 4
    public static let g: UInt32 = 5
    public static let z: UInt32 = 6
    public static let x: UInt32 = 7
    public static let c: UInt32 = 8
    public static let v: UInt32 = 9
    public static let b: UInt32 = 11
    public static let q: UInt32 = 12
    public static let w: UInt32 = 13
    public static let e: UInt32 = 14
    public static let r: UInt32 = 15
    public static let y: UInt32 = 16
    public static let t: UInt32 = 17
    public static let leftBracket: UInt32 = 33
    public static let rightBracket: UInt32 = 30
    public static let `return`: UInt32 = 36
    public static let n: UInt32 = 45
    public static let tab: UInt32 = 48
    public static let space: UInt32 = 49
    public static let delete: UInt32 = 51
    public static let escape: UInt32 = 53
    public static let f5: UInt32 = 96
    public static let f6: UInt32 = 97
    public static let f7: UInt32 = 98
    public static let f3: UInt32 = 99
    public static let f8: UInt32 = 100
    public static let f9: UInt32 = 101
    public static let f11: UInt32 = 103
    public static let f10: UInt32 = 109
    public static let f12: UInt32 = 111
    public static let home: UInt32 = 115
    public static let pageUp: UInt32 = 116
    public static let forwardDelete: UInt32 = 117
    public static let f4: UInt32 = 118
    public static let end: UInt32 = 119
    public static let f2: UInt32 = 120
    public static let pageDown: UInt32 = 121
    public static let f1: UInt32 = 122
    public static let left: UInt32 = 123
    public static let right: UInt32 = 124
    public static let down: UInt32 = 125
    public static let up: UInt32 = 126

    public static func asciiKey(for char: Character) -> (keyCode: UInt32, extraModifiers: UInt32)? {
        switch char {
        case "a": return (0, 0)
        case "b": return (11, 0)
        case "c": return (8, 0)
        case "d": return (2, 0)
        case "e": return (14, 0)
        case "f": return (3, 0)
        case "g": return (5, 0)
        case "h": return (4, 0)
        case "i": return (34, 0)
        case "j": return (38, 0)
        case "k": return (40, 0)
        case "l": return (37, 0)
        case "m": return (46, 0)
        case "n": return (45, 0)
        case "o": return (31, 0)
        case "p": return (35, 0)
        case "q": return (12, 0)
        case "r": return (15, 0)
        case "s": return (1, 0)
        case "t": return (17, 0)
        case "u": return (32, 0)
        case "v": return (9, 0)
        case "w": return (13, 0)
        case "x": return (7, 0)
        case "y": return (16, 0)
        case "z": return (6, 0)
        case "A"..."Z":
            if let lower = char.lowercased().first, let base = asciiKey(for: lower) {
                return (base.keyCode, MacModifiers.shift)
            }
            return nil
        case "0": return (29, 0)
        case "1": return (18, 0)
        case "2": return (19, 0)
        case "3": return (20, 0)
        case "4": return (21, 0)
        case "5": return (23, 0)
        case "6": return (22, 0)
        case "7": return (26, 0)
        case "8": return (28, 0)
        case "9": return (25, 0)
        case " ": return (49, 0)
        case "\n", "\r": return (36, 0)
        case "\t": return (48, 0)
        case "-": return (27, 0)
        case "_": return (27, MacModifiers.shift)
        case "=": return (24, 0)
        case "+": return (24, MacModifiers.shift)
        case "[": return (33, 0)
        case "{": return (33, MacModifiers.shift)
        case "]": return (30, 0)
        case "}": return (30, MacModifiers.shift)
        case "\\": return (42, 0)
        case "|": return (42, MacModifiers.shift)
        case ";": return (41, 0)
        case ":": return (41, MacModifiers.shift)
        case "'": return (39, 0)
        case "\"": return (39, MacModifiers.shift)
        case ",": return (43, 0)
        case "<": return (43, MacModifiers.shift)
        case ".": return (47, 0)
        case ">": return (47, MacModifiers.shift)
        case "/": return (44, 0)
        case "?": return (44, MacModifiers.shift)
        case "`": return (50, 0)
        case "~": return (50, MacModifiers.shift)
        case "!": return (18, MacModifiers.shift)
        case "@": return (19, MacModifiers.shift)
        case "#": return (20, MacModifiers.shift)
        case "$": return (21, MacModifiers.shift)
        case "%": return (23, MacModifiers.shift)
        case "^": return (22, MacModifiers.shift)
        case "&": return (26, MacModifiers.shift)
        case "*": return (28, MacModifiers.shift)
        case "(": return (25, MacModifiers.shift)
        case ")": return (29, MacModifiers.shift)
        default: return nil
        }
    }
}

public enum TouchMode: String, CaseIterable, Identifiable, Sendable {
    case directTouch = "direct_touch"
    case trackpad = "trackpad"

    public var id: String { rawValue }

    @MainActor
    public var label: String {
        switch self {
        case .directTouch: return L10nStore.shared.t("mode.direct_touch")
        case .trackpad: return L10nStore.shared.t("mode.trackpad")
        }
    }
}

public enum VideoFitMode: String, CaseIterable, Identifiable, Sendable {
    case fit = "fit"
    case fill = "fill"

    public var id: String { rawValue }

    @MainActor
    public var label: String {
        switch self {
        case .fit: return L10nStore.shared.t("fit.short")
        case .fill: return L10nStore.shared.t("fill.short")
        }
    }
}

public enum RemoteBezelMode: String, CaseIterable, Identifiable, Sendable {
    case handheldBezel = "handheld_bezel"
    case frameless = "frameless"

    public var id: String { rawValue }

    @MainActor
    public var label: String {
        switch self {
        case .handheldBezel: return L10nStore.shared.t("ws.bezel_mode_handheld")
        case .frameless: return L10nStore.shared.t("ws.bezel_mode_frameless")
        }
    }
}

public enum SplitFocusMode: String, CaseIterable, Identifiable, Sendable {
    case full
    case leftList
    case rightChat

    public var id: String { rawValue }

    @MainActor
    public var label: String {
        switch self {
        case .full: return L10nStore.shared.t("ws.split_full")
        case .leftList: return L10nStore.shared.t("ws.split_left")
        case .rightChat: return L10nStore.shared.t("ws.split_right")
        }
    }
}

struct ResolvedStreamQuality: Equatable, Sendable {
    let maxLongEdge: UInt32
    let maxFPS: UInt32
    let maxBitrateKbps: UInt32
    let preferHEVC: Bool
}

public enum StreamQualityPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto = "auto"
    case stable = "stable"
    case high = "high"
    case locked = "locked"
    case balanced = "balanced"
    case smooth = "smooth"
    case low = "low"

    public var id: String { rawValue }

    /// Top-level three-tier quality choices; the full seven presets stay available under advanced.
    public static let compactCases: [StreamQualityPreset] = [.stable, .smooth, .low]

    /// Maps legacy or advanced presets onto the nearest top-level tier.
    public var compactTier: StreamQualityPreset {
        switch self {
        case .auto, .stable, .high, .locked, .balanced:
            return .stable
        case .smooth:
            return .smooth
        case .low:
            return .low
        }
    }

    @MainActor
    public var compactLabel: String {
        switch compactTier {
        case .smooth:
            return L10nStore.shared.t("quality.compact.smooth")
        case .low:
            return L10nStore.shared.t("quality.compact.low")
        default:
            return L10nStore.shared.t("quality.compact.clear")
        }
    }

    public var modeCode: UInt32 {
        switch self {
        case .auto: return 0
        case .stable: return 6
        case .high: return 1
        case .locked: return 5
        case .balanced: return 2
        case .smooth: return 3
        case .low: return 4
        }
    }

    public var maxLongEdge: UInt32 {
        switch self {
        case .auto: return 0
        case .stable, .balanced: return 1920
        case .high, .locked: return 2560
        case .smooth: return 1280
        case .low: return 960
        }
    }

    public var maxFPS: UInt32 {
        switch self {
        case .auto: return 0
        case .high, .locked: return 60
        case .balanced: return 45
        case .stable, .smooth: return 30
        case .low: return 24
        }
    }

    public var maxBitrateKbps: UInt32 {
        switch self {
        case .auto: return 0
        case .high, .locked: return 8500
        case .stable: return 4500
        case .balanced: return 3400
        case .smooth: return 1500
        case .low: return 780
        }
    }

    public var preferHEVC: Bool {
        self != .high
    }

    func resolve(for link: LinkQualityState, highRefreshEnabled: Bool = false, highFPSAllowed: Bool = true) -> ResolvedStreamQuality {
        let isAutoOrStable = self == .stable || self == .auto
        let isLAN = link.linkMode == "lan"
        let clarityLAN = isLAN && [.stable, .high, .locked].contains(self)
        let preferH264LowLatency = (isLAN || (link.fastDirect && link.rttMs > 0 && link.rttMs < 40)) &&
            self != .smooth && self != .low
        let resolvedPreferHEVC: Bool = if link.isRelay {
            true
        } else if preferH264LowLatency {
            false
        } else {
            preferHEVC
        }
        let effectiveHighRefresh = highRefreshEnabled && highFPSAllowed
        let rawFPS: UInt32
        if effectiveHighRefresh && isLAN && (isAutoOrStable || self == .high) {
            rawFPS = 120
        } else if effectiveHighRefresh && link.fastDirect && link.rttMs > 0 && link.rttMs < 20 && (isAutoOrStable || self == .high) {
            rawFPS = 90
        } else if (isLAN || link.fastDirect) && isAutoOrStable {
            rawFPS = 60
        } else if self == .stable && (link.linkMode == "wan_direct" || link.linkMode == "tailscale") && link.rttMs >= 53 && link.rttMs < 110 {
            rawFPS = 45
        } else if link.isRelay && self == .stable {
            // Keep a fixed ceiling on Relay; the host's hysteresis-guarded RelayRTTProfile
            // and Rust VideoPacer own real-time RTT/congestion adaptation without client flapping.
            rawFPS = 60
        } else {
            rawFPS = maxFPS
        }
        let resolvedFPS: UInt32 = highFPSAllowed ? rawFPS : min(rawFPS, 30)
        let resolvedBitrate: UInt32
        if effectiveHighRefresh && isLAN && (self == .auto || self == .stable || self == .high) {
            resolvedBitrate = 22000
        } else if clarityLAN {
            resolvedBitrate = 16000
        } else if link.fastDirect && self == .stable {
            resolvedBitrate = 7500
        } else if link.isRelay && self == .stable {
            resolvedBitrate = 5500
        } else {
            resolvedBitrate = maxBitrateKbps
        }
        return ResolvedStreamQuality(
            maxLongEdge: isLAN && self == .stable ? 2560 : maxLongEdge,
            maxFPS: resolvedFPS,
            maxBitrateKbps: resolvedBitrate,
            preferHEVC: resolvedPreferHEVC
        )
    }

    @MainActor
    public var shortLabel: String {
        L10nStore.shared.t("quality.\(rawValue)")
    }

    @MainActor
    public var detailLabel: String {
        L10nStore.shared.t("quality.\(rawValue).detail")
    }
}

public enum FullDesktopViewMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case autoLandscape = "auto_landscape"
    case portraitFocus = "portrait_focus"
    case fitOverview = "fit"

    public var id: String { rawValue }

    @MainActor
    public var label: String {
        switch self {
        case .autoLandscape: return L10nStore.shared.t("ws.desktop_view_auto_landscape")
        case .portraitFocus: return L10nStore.shared.t("ws.desktop_view_portrait_focus")
        case .fitOverview: return L10nStore.shared.t("ws.desktop_view_fit")
        }
    }
}

public enum ConnectionPhase: Equatable, Sendable {
    case idle
    case connecting
    case connected(String)
    case error(String)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    public var isConnecting: Bool {
        if case .connecting = self { return true }
        return false
    }
}

public enum ConnectionMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case dingpin
    case tailscale

    public var id: Self { self }

    @MainActor
    public var label: String {
        L10nStore.shared.t(self == .dingpin ? "connection.dingpin" : "connection.tailscale")
    }

    static func isTailscaleAddress(_ raw: String) -> Bool {
        let host: String
        if raw.hasPrefix("["), let close = raw.firstIndex(of: "]") {
            host = String(raw[raw.index(after: raw.startIndex)..<close])
        } else {
            let parts = raw.split(separator: ":", omittingEmptySubsequences: false)
            host = parts.count == 2 ? String(parts[0]) : raw
        }
        if host.contains(":"), !host.lowercased().hasPrefix("::ffff:") {
            let segments = host.split(separator: ":", omittingEmptySubsequences: false).prefix(3)
                .compactMap { UInt16($0, radix: 16) }
            return segments == [0xfd7a, 0x115c, 0xa1e0]
        }
        let ipv4 = host.split(separator: ":").last ?? Substring(host)
        let bytes = ipv4.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        return bytes.count == 4 && bytes[0] == 100 && (64...127).contains(bytes[1])
    }
}

struct ConnectionOptions: Encodable {
    let mode: ConnectionMode
    let peer_hint: String
    let device_code: String
    let lan_address: String
    let cert_fingerprint: String
}

public struct DingPinPairUri: Equatable, Sendable {
    public let code: String
    public let ticket: String
    public let pin: String
    public let lanIp: String
    public let tsIp: String
    public let port: Int
    public let name: String
    public let deviceID: String
    public let certFingerprint: String
    public let network: Bool

    var dingPinTarget: String {
        guard network else { return "" }
        if !ticket.isEmpty { return ticket }
        let digits = code.filter(\.isASCII).filter(\.isNumber)
        if digits.count == 9 { return digits }
        return ConnectionMode.isTailscaleAddress(lanIp) ? "" : lanIp
    }

    func canReconnectFromScanner(savedID: String?, trustedFingerprint: String?) -> Bool {
        !deviceID.isEmpty && deviceID == savedID && certFingerprint.count == 64 &&
            certFingerprint.lowercased() == trustedFingerprint?.lowercased()
    }

    public static func parse(_ raw: String) -> DingPinPairUri? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let components = URLComponents(string: trimmed) else {
            return nil
        }
        let scheme = (components.scheme ?? "").lowercased()
        // Accept unified tally:// URI plus silent internal compatibility schemes.
        guard scheme == "tally" || scheme == "dingpin" || scheme == "dingpin-uu" || scheme == "openuu" else {
            return nil
        }
        var queryMap: [String: String] = [:]
        for item in components.queryItems ?? [] {
            queryMap[item.name] = item.value ?? ""
        }
        let code = (queryMap["code"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let ticket = (queryMap["ticket"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let pin = (queryMap["pin"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let lanIp = (queryMap["lan"] ?? queryMap["host"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let tsIp = (queryMap["ts"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let port = Int(queryMap["port"] ?? "") ?? DingPinLinkConstants.defaultPort
        let name = (queryMap["name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty || !ticket.isEmpty || !lanIp.isEmpty || !tsIp.isEmpty else {
            return nil
        }
        return DingPinPairUri(
            code: code,
            ticket: ticket,
            pin: pin,
            lanIp: lanIp,
            tsIp: tsIp,
            port: (1...65535).contains(port) ? port : DingPinLinkConstants.defaultPort,
            name: name,
            deviceID: (queryMap["id"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            certFingerprint: (queryMap["fp"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            network: queryMap["network"] != "0"
        )
    }
}

public struct ManagedNetworkEndpoints: Decodable, Sendable {
    public let cloud_url: String
    public let cloud_entitlement_pubkey: String
    public let coord_url: String
    public let relay_url: String
    public let relay_configured: Bool
    public let direct_domains: [String]
    public let stun_hosts: [String]
    public let releases_page_url: String
    public let sparkle_feed_url: String
    public let is_cloud_managed: Bool

    public init(
        cloud_url: String = "",
        cloud_entitlement_pubkey: String = "",
        coord_url: String = "",
        relay_url: String = "",
        relay_configured: Bool = false,
        direct_domains: [String] = [],
        stun_hosts: [String] = [],
        releases_page_url: String = "https://github.com/daQzi/tally-agent/releases/",
        sparkle_feed_url: String = "https://github.com/daQzi/tally-agent/releases/latest/download/appcast.xml",
        is_cloud_managed: Bool = false
    ) {
        self.cloud_url = cloud_url
        self.cloud_entitlement_pubkey = cloud_entitlement_pubkey
        self.coord_url = coord_url
        self.relay_url = relay_url
        self.relay_configured = relay_configured
        self.direct_domains = direct_domains
        self.stun_hosts = stun_hosts
        self.releases_page_url = releases_page_url
        self.sparkle_feed_url = sparkle_feed_url
        self.is_cloud_managed = is_cloud_managed
    }
}

public struct SelfHostedBootstrapResult: Decodable, Sendable {
    public let ok: Bool
    public let coord_url: String?
    public let relay_urls: [String]?
    public let direct_domains: [String]?
    public let error: String?
}

public struct TrustedPeerModel: Codable, Identifiable, Hashable, Sendable {
    public let device_id: String
    public let device_name: String
    public let cert_fingerprint: String
    public let endpoint_id: String
    public let device_code: String
    public let last_relay_url: String
    public let last_ticket: String
    public let last_connected_ms: UInt64
    public let last_tailscale_ip: String?

    public var id: String { device_id }

    public var connectTarget: String {
        if device_code.count == 9 { return device_code }
        if !last_ticket.isEmpty { return last_ticket }
        if !device_id.isEmpty { return device_id }
        return endpoint_id
    }
}

public struct IdentitySnapshotModel: Codable, Sendable {
    public let device_id: String
    public let device_name: String
    public let device_code: String
    public let formatted_code: String
    public let endpoint_id: String
    public let last_connected_peer: String?
    public let host_ticket: String
    public let coord_status: String
    public let trusted_peers: [TrustedPeerModel]
}

public struct DiscoveredPeerModel: Codable, Identifiable, Hashable, Sendable {
    public let device_id: String
    public let device_name: String
    public let os: String
    public let addresses: [String]
    public let port: UInt16
    public let protocol_version: UInt32
    public let device_code: String?
    public let endpoint_id: String?

    public var id: String { device_id }

    public var primaryAddress: String {
        addresses.first(where: { !$0.contains(":") }) ?? addresses.first ?? ""
    }
}

public struct DeviceProbeQueryModel: Codable, Sendable {
    public let id: String
    public let target: String
    public let pin: String
    public let port: Int
    public let mode: ConnectionMode
    public let peer_hint: String
    public let cert_fingerprint: String
    public let endpoint_id: String
    public let lan_address: String
    public let lan_port: Int

    public init(
        id: String,
        target: String,
        pin: String,
        port: Int,
        mode: ConnectionMode,
        peer_hint: String,
        cert_fingerprint: String,
        endpoint_id: String = "",
        lan_address: String = "",
        lan_port: Int = 0
    ) {
        self.id = id
        self.target = target
        self.pin = pin
        self.port = port
        self.mode = mode
        self.peer_hint = peer_hint
        self.cert_fingerprint = cert_fingerprint
        self.endpoint_id = endpoint_id
        self.lan_address = lan_address
        self.lan_port = lan_port
    }
}

public struct DeviceProbeResultModel: Codable, Sendable {
    public let id: String
    public let online: Bool
    public let via: String
    public let remote_name: String

    @MainActor
    public var label: String {
        switch via {
        case "lan": return L10nStore.shared.t("online.lan")
        case "wan": return L10nStore.shared.t("online.wan")
        case "tailscale": return L10nStore.shared.t("online.tailscale")
        default: return L10nStore.shared.t("online.offline")
        }
    }
}

public struct AppWindowBrief: Codable, Identifiable, Hashable, Sendable {
    public let window_id: UInt32
    public let title: String
    public let is_minimized: Bool
    public let is_fullscreen: Bool
    public let location_hint: String
    // The app list is grouped by bundle, but each window still belongs to its original process.
    var ownerPID: UInt32? = nil

    public var id: UInt32 { window_id }

    public init(
        window_id: UInt32,
        title: String,
        is_minimized: Bool = false,
        is_fullscreen: Bool = false,
        location_hint: String = ""
    ) {
        self.window_id = window_id
        self.title = title
        self.is_minimized = is_minimized
        self.is_fullscreen = is_fullscreen
        self.location_hint = location_hint
    }
}

struct AppWindowPreview: Decodable, Sendable {
    let requestId, bundleId, imageBase64: String
    let windowId, pid: UInt32

    func matches(request: String?, app: RemoteAppSummary?) -> Bool {
        guard let app, requestId == request, bundleId.caseInsensitiveCompare(app.bundle_id) == .orderedSame,
              pid > 0, !imageBase64.isEmpty, imageBase64.utf8.count <= 60000 else { return false }
        return app.windows?.contains { $0.id == windowId && $0.ownerPID == pid } == true
    }
}

struct RemoteWindowTarget: Equatable, Sendable {
    let bundleID: String
    let windowID: UInt32

    var isDesktop: Bool {
        windowID == DingPinLinkConstants.fullDesktopWindowID && bundleID == DingPinLinkConstants.fullDesktopBundleID
    }

    var canResume: Bool {
        isDesktop || (windowID != 0 && windowID != DingPinLinkConstants.fullDesktopWindowID &&
            !bundleID.isEmpty && bundleID != DingPinLinkConstants.fullDesktopBundleID)
    }

    func retryID(in apps: [RemoteAppSummary]) -> UInt32? {
        if isDesktop { return windowID }
        guard !bundleID.isEmpty, bundleID != DingPinLinkConstants.fullDesktopBundleID,
              let candidates = apps.first(where: { $0.bundle_id.caseInsensitiveCompare(bundleID) == .orderedSame })?.windows else { return nil }
        if windowID == 0 { return candidates.count == 1 ? candidates.first?.id : nil }
        return canResume && candidates.contains { $0.id == windowID } ? windowID : nil
    }

    func find(in windows: [WindowTopologyItem], apps: [RemoteAppSummary]) -> WindowTopologyItem? {
        let candidates = windows.filter {
            let owner = $0.bundle_id ?? ""
            return $0.kind != 2 && (owner.isEmpty || bundleID.isEmpty || owner.caseInsensitiveCompare(bundleID) == .orderedSame)
        }
        if windowID != 0 { return candidates.first(where: { $0.window_id == windowID }) }
        guard !bundleID.isEmpty else { return nil }
        // Older hosts report owning app and window IDs through the app library.
        let legacyIDs = Set(apps.filter { $0.bundle_id.caseInsensitiveCompare(bundleID) == .orderedSame }
            .flatMap { ($0.windows ?? []).map(\.window_id) })
        let appWindows = candidates.filter {
            $0.bundle_id?.isEmpty == false || legacyIDs.contains($0.window_id) || legacyIDs.contains($0.parent_window_id)
        }
        return appWindows.first(where: { $0.kind == 0 && $0.parent_window_id == 0 })
            ?? appWindows.first(where: { $0.kind == 0 }) ?? appWindows.first
    }
}

public struct RemoteAppSummary: Codable, Identifiable, Hashable, Sendable {
    public let bundle_id: String
    public let name: String
    public let pid: UInt32
    public let window_count: UInt32
    public let icon_png_b64: String?
    public let is_installed_only: Bool?
    public let mru_rank: UInt32?
    public let windows: [AppWindowBrief]?
    public let english_name: String?
    public let cannot_quit: Bool?
    public let zoom_steps: Int32?
    public let is_zoomable: Bool?

    public var id: String { "\(bundle_id)-\(pid)-\(is_installed_only == true ? "inst" : "run")" }

    static func grouped(_ entries: [Self]) -> [Self] {
        let groups = Dictionary(grouping: entries, by: { $0.bundle_id.lowercased() })
        var seen = Set<String>()
        return entries.compactMap { entry in
            let key = entry.bundle_id.lowercased()
            guard !key.isEmpty, key != DingPinLinkConstants.fullDesktopBundleID, key != "com.tencent.xinwechat.wechathelper",
                  seen.insert(key).inserted, let peers = groups[key] else { return nil }
            let app = peers.first(where: { $0.is_installed_only != true }) ?? entry
            var ids = Set<UInt32>()
            let windows = peers.flatMap { peer in
                (peer.windows ?? []).map { brief in
                    var window = brief
                    window.ownerPID = peer.pid
                    return window
                }
            }.filter {
                $0.id != 0 && $0.id != DingPinLinkConstants.fullDesktopWindowID && ids.insert($0.id).inserted
            }
            return Self(bundle_id: app.bundle_id, name: app.name, pid: app.pid,
                        window_count: UInt32(windows.count), icon_png_b64: app.icon_png_b64,
                        is_installed_only: app.is_installed_only, mru_rank: app.mru_rank, windows: windows,
                        english_name: app.english_name, cannot_quit: app.cannot_quit,
                        zoom_steps: app.zoom_steps, is_zoomable: app.is_zoomable)
        }
    }

    func preferredWindow(last: UInt32, pinned: [UInt32]) -> UInt32 {
        let available = windows ?? []
        let valid = Set(available.map(\.id))
        return ([last] + pinned).first(where: valid.contains) ?? available.first(where: { !$0.is_minimized })?.id ?? available.first?.id ?? 0
    }
}

public struct WindowTopologyItem: Codable, Identifiable, Hashable, Sendable {
    public let window_id: UInt32
    public let bundle_id: String?
    public let parent_window_id: UInt32
    public let kind: Int
    public let rel_x: Float
    public let rel_y: Float
    public let width: Float
    public let height: Float
    public let title: String
    public let icon_png_b64: String?

    public var id: UInt32 { window_id }

    private var rootWindowID: UInt32 { parent_window_id == 0 ? window_id : parent_window_id }

    func isInSameApp(as other: WindowTopologyItem) -> Bool {
        if let bundle_id, !bundle_id.isEmpty, let otherBundle = other.bundle_id, !otherBundle.isEmpty {
            return bundle_id.caseInsensitiveCompare(otherBundle) == .orderedSame
        }
        return rootWindowID == other.rootWindowID
    }

    public init(
        window_id: UInt32,
        parent_window_id: UInt32 = 0,
        kind: Int = 0,
        rel_x: Float = 0,
        rel_y: Float = 0,
        width: Float = 0,
        height: Float = 0,
        title: String = "",
        icon_png_b64: String? = nil,
        bundle_id: String? = nil
    ) {
        self.window_id = window_id
        self.parent_window_id = parent_window_id
        self.kind = kind
        self.rel_x = rel_x
        self.rel_y = rel_y
        self.width = width
        self.height = height
        self.title = title
        self.icon_png_b64 = icon_png_b64
        self.bundle_id = bundle_id
    }

    @MainActor
    public var displayTitle: String {
        if !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return title
        }
        if window_id == DingPinLinkConstants.fullDesktopWindowID {
            return L10nStore.shared.t("device.full_desktop")
        }
        return L10nStore.shared.f("device.window_num", String(window_id))
    }
}

public struct NewWindowFollowBanner: Equatable, Sendable {
    public let windowId: UInt32
    public let title: String
    public let previousWindowId: UInt32

    public init(windowId: UInt32, title: String, previousWindowId: UInt32) {
        self.windowId = windowId
        self.title = title
        self.previousWindowId = previousWindowId
    }
}

public struct RemoteFsEntry: Codable, Identifiable, Hashable, Sendable {
    public let name: String
    public let path: String
    public let is_dir: Bool
    public let size: UInt64
    public let modified_ms: UInt64
    public let is_symlink: Bool?
    public let read_only: Bool?

    public var id: String { path }
}

public struct ControlEventMessage: Codable, Sendable {
    public let type: String
    public let window_id: UInt32?
    public let bundle_id: String?
    public let x: Float?
    public let y: Float?
    public let width: Float?
    public let height: Float?
    public let text: String?
    public let app_bundle_id: String?
    public let title: String?
    public let subtitle: String?
    public let body: String?
    public let timestamp_ms: UInt64?
    public let badge_text: String?
    public let kind: String?
    public let hotspot_x: Float?
    public let hotspot_y: Float?
    public let content_hash: String?
    public let clip_kind: Int32?
    public let mime_type: String?
    public let image_b64: String?
    public let blob_id: String?
    public let local_path: String?
    public let filename: String?
    public let received_bytes: UInt64?
    public let total_bytes: UInt64?
    public let link_mode: String?
    public let rtt_ms: UInt32?
    public let remote_addr: String?
    public let windows: [WindowTopologyItem]?
    public let apps: [RemoteAppSummary]?
    public let payload_json: String?
    // Phase 6: Remote File Manager & Remote Terminal
    public let request_id: String?
    public let ok: Bool?
    public let error: String?
    public let resolved_path: String?
    public let parent_path: String?
    public let entries: [RemoteFsEntry]?
    public let entry: RemoteFsEntry?
    public let offset: UInt64?
    public let total_size: UInt64?
    public let eof: Bool?
    public let data_b64: String?
    public let session_id: String?
    public let cwd: String?
    public let shell: String?
    public let exit_code: Int32?
    public let reason: String?
}

public struct CompanionQuickPreset: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let label: String
    public let kind: String
    public let payload: String
    public let prominent: Bool?
}

public struct CompanionPinSummary: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let appName: String
    public let title: String
    public let bundleID: String
    public let profile: String
    public let profileLabel: String
    public let stateLabel: String
    public let ocrSummary: String?
    public let alertHeadline: String?
    public let isReflowed: Bool?
    public let aspectRatio: Double?
    public let supportsReflow: Bool?
    public let sourceKind: String?
    public let isFullDesktop: Bool?
    public let quickPresets: [CompanionQuickPreset]?
    public let isWatching: Bool?
    public let isListening: Bool?
    public let unreadAlertCount: Int?
    public let alertSeverity: String?
    public let alertSummary: String?
    public let iconBase64: String?
    public let windowId: UInt32?
}

public struct RemotePinThumbnail: Codable, Sendable {
    public let pinId: String
    public let imageBase64: String
    public let width: Int
    public let height: Int
    public let updatedAtMs: UInt64?
}

public struct RemoteWatchAlertPush: Codable, Identifiable, Sendable {
    public let alertId: String
    public let pinId: String
    public let appName: String
    public let bundleId: String
    public let headline: String
    public let summary: String
    public let severity: String
    public let timestampMs: UInt64?
    public let thumbnailBase64: String?
    public let deviceCode: String?
    public let agentKind: String?
    public let deepLink: String?

    public var id: String { alertId }
}

public struct RemoteListenTranscriptItem: Codable, Identifiable, Sendable {
    public let id: String
    public let speaker: String
    public let text: String
    public let isFinal: Bool
    public let elapsedSeconds: Double
}

public struct RemoteListenCardItem: Codable, Identifiable, Sendable {
    public let id: String
    public let questionSummary: String
    public let markdownAnswer: String
    public let providerLabel: String
    public let isStreaming: Bool
}

public struct RemoteListenSessionSummary: Codable, Identifiable, Sendable {
    public let pinId: String
    public let isStandalone: Bool?
    public let appName: String
    public let title: String
    public let isListening: Bool
    public let elapsedClockText: String
    public let statusBanner: String
    public let entries: [RemoteListenTranscriptItem]
    public let activeWindowPartial: String?
    public let activeMicPartial: String?
    public let cards: [RemoteListenCardItem]

    public var id: String { pinId }
}

public struct DingPinSkillOption: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let badge: String
    public let summary: String
}

public struct DingPinQuickChip: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let label: String
    public let actionKind: String
}

public struct DingPinWatchTimelineItem: Codable, Identifiable, Hashable, Sendable {
    public let unread: Bool?
    public let timestampMs: Int64?
    public let activity: String?
    public let evidence: String?
    public let id: String
    public let kind: String
    public let timeText: String
    public let headline: String
    public let summary: String
    public let markdown: String?
    public let severity: String
    public let imageBase64: String?

    public var renderMarkdown: String {
        if let markdown, !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return markdown
        }
        return summary
    }

    public init(
        unread: Bool? = nil,
        timestampMs: Int64? = nil,
        activity: String? = nil,
        evidence: String? = nil,
        id: String,
        kind: String,
        timeText: String = "",
        headline: String = "",
        summary: String = "",
        markdown: String? = nil,
        severity: String = "info",
        imageBase64: String? = nil
    ) {
        self.unread = unread
        self.timestampMs = timestampMs
        self.activity = activity
        self.evidence = evidence
        self.id = id
        self.kind = kind
        self.timeText = timeText
        self.headline = headline
        self.summary = summary
        self.markdown = markdown
        self.severity = severity
        self.imageBase64 = imageBase64
    }
}

public enum MarkdownPlainText {
    public static func strip(_ source: String) -> String {
        let normalized = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var cleaned: [String] = []
        for rawLine in normalized.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if trimmed.contains("|"), trimmed.contains("-"),
               trimmed.unicodeScalars.allSatisfy(CharacterSet(charactersIn: "|-: \t").contains) {
                continue
            }
            var line = trimmed
            line = line.replacingOccurrences(of: #"^\s{0,3}#{1,6}\s+"#, with: "", options: .regularExpression)
            line = line.replacingOccurrences(of: #"^\s{0,3}>\s*"#, with: "", options: .regularExpression)
            line = line.replacingOccurrences(of: #"```[A-Za-z0-9_+-]*"#, with: " ", options: .regularExpression)
            line = line.replacingOccurrences(of: #"\[([^\]]+)\]\(([^)]+)\)"#, with: "$1", options: .regularExpression)
            line = line
                .replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "__", with: "")
                .replacingOccurrences(of: "~~", with: "")
                .replacingOccurrences(of: "`", with: "")
                .replacingOccurrences(of: "|", with: " ")
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            if !line.isEmpty { cleaned.append(line) }
        }
        return cleaned.joined(separator: " ")
    }
}

struct WorkspaceRead: Equatable {
    let host: String
    let pin: String
    let window: UInt32
    let bot: String?
    let event: String

    func matches(host: String, pin: String?, window: UInt32, control: Bool, unread: Bool, bot: String?) -> Bool {
        control && unread && !host.isEmpty && self.host == host && self.pin == pin && self.window == window
            && window != 0 && !event.isEmpty && self.bot == bot
    }

    static func batches(_ ids: [String]) -> [[String]] {
        var seen = Set<String>()
        let unique = ids.filter { !$0.isEmpty && seen.insert($0).inserted }
        return stride(from: 0, to: unique.count, by: 120).map { Array(unique[$0..<min($0 + 120, unique.count)]) }
    }
}

struct InboxRow: Identifiable {
    let pin: CompanionPinSummary
    let entry: DingPinWatchTimelineItem?
    var id: String { pin.id + ":" + (entry?.id ?? "legacy") }

    static func unread(_ pins: [CompanionPinSummary], rules: [String: DingPinWatchRuleState]) -> [Self] {
        pins.flatMap { pin -> [Self] in
            let rule = rules[pin.id]
            let pending = rule?.live?.bot?.pending ?? []
            let ids = Set(pending.map(\.id))
            let items = rule?.timelineItems.filter { $0.unread == true && !ids.contains($0.id) } ?? []
            let rows = (pending + items).map { Self(pin: pin, entry: $0) }
            if rows.isEmpty && (pin.unreadAlertCount ?? 0) > 0 { return [Self(pin: pin, entry: nil)] }
            return rows
        }.sorted { ($0.entry?.timestampMs ?? 0) > ($1.entry?.timestampMs ?? 0) }
    }
}

struct GroupedInboxAlert: Identifiable {
    let id: String
    let primaryPin: CompanionPinSummary
    let rows: [InboxRow]
    let latestEntry: DingPinWatchTimelineItem?
    let count: Int
    let latestSummary: String
    let secondaryLines: [String]
    let hiddenCount: Int
    let highestSeverity: String

    private static func normalizeSnippet(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("|") || text.hasSuffix("｜") {
            text.removeLast()
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    private static func entrySummary(for row: InboxRow) -> String {
        let candidates = [
            row.entry?.summary,
            row.entry?.headline,
            row.pin.alertSummary,
            row.pin.alertHeadline,
            row.pin.stateLabel
        ]
        let raw = candidates
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? ""
        return MarkdownPlainText.strip(raw)
    }

    static func group(_ rows: [InboxRow]) -> [Self] {
        var order: [String] = []
        var buckets: [String: [InboxRow]] = [:]
        for row in rows {
            let bundle = row.pin.bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let key = bundle.isEmpty ? row.pin.id : bundle
            if buckets[key] == nil { order.append(key) }
            buckets[key, default: []].append(row)
        }
        return order.compactMap { key in
            guard let items = buckets[key], let first = items.first else { return nil }
            let count = items.contains(where: { $0.entry != nil })
                ? items.count
                : max(1, first.pin.unreadAlertCount ?? 1)
            let latestRaw = entrySummary(for: first)
            let latestNorm = normalizeSnippet(latestRaw)
            var seenNorms: Set<String> = latestNorm.isEmpty ? [] : [latestNorm]
            var secondary: [String] = []
            for row in items.dropFirst() {
                guard secondary.count < 2 else { break }
                let text = entrySummary(for: row)
                let norm = normalizeSnippet(text)
                guard !norm.isEmpty else { continue }
                if !latestNorm.isEmpty && latestNorm.hasPrefix(norm) { continue }
                if !seenNorms.insert(norm).inserted { continue }
                secondary.append(text)
            }
            let hidden = max(0, count - 1 - secondary.count)
            let severities = items.map { ($0.entry?.severity ?? first.pin.alertSeverity ?? "info").lowercased() }
            let highest = severities.contains("critical") ? "critical" : (severities.contains("warning") ? "warning" : "info")
            return Self(
                id: key,
                primaryPin: first.pin,
                rows: items,
                latestEntry: first.entry,
                count: count,
                latestSummary: latestRaw,
                secondaryLines: secondary,
                hiddenCount: hidden,
                highestSeverity: highest
            )
        }
    }
}

public struct BotLive: Codable, Sendable {
    public let id, name, status, focus, result: String
    public let paused, canAsk: Bool
    public let canResume: Bool?
    public let quickStart: String?
    public let canUnshare: Bool?
    public let pending: [DingPinWatchTimelineItem]
    public let profiles: [String: String]
    public let notes: String?
    public let recentEvents: [DingPinWatchTimelineItem]?

    public init(
        id: String,
        name: String,
        status: String,
        focus: String,
        result: String,
        paused: Bool,
        canAsk: Bool,
        canResume: Bool? = true,
        quickStart: String? = nil,
        canUnshare: Bool? = false,
        pending: [DingPinWatchTimelineItem] = [],
        profiles: [String: String] = [:],
        notes: String? = nil,
        recentEvents: [DingPinWatchTimelineItem]? = nil
    ) {
        self.id = id
        self.name = name
        self.status = status
        self.focus = focus
        self.result = result
        self.paused = paused
        self.canAsk = canAsk
        self.canResume = canResume
        self.quickStart = quickStart
        self.canUnshare = canUnshare
        self.pending = pending
        self.profiles = profiles
        self.notes = notes
        self.recentEvents = recentEvents
    }
}

public enum TimelineStatusTone: Sendable, Equatable {
    case success
    case warning
    case error
    case neutral
}

public struct FormattedTimelineEntry: Identifiable, Sendable {
    public let item: DingPinWatchTimelineItem
    public let cleanedHeadline: String
    public let cleanedMarkdown: String
    public let previewText: String
    public let statusTag: String?
    public let statusTone: TimelineStatusTone
    public let repeatCount: Int
    public let isUnread: Bool

    public var id: String { item.id }
}

public struct FormattedPinDetailResult: Sendable {
    public let summaryNote: String?
    public let entries: [FormattedTimelineEntry]
}

public enum PinDetailTimelineFormatter {
    private static let statusRules: [(phrase: String, tag: String, tone: TimelineStatusTone)] = [
        ("已完成本轮任务", "已完成", .success),
        ("任务完成", "已完成", .success),
        ("Completed", "Completed", .success),
        ("正在等待你确认", "等待确认", .warning),
        ("等待你回答问题", "等待回复", .warning),
        ("等待确认", "等待确认", .warning),
        ("需要确认", "等待确认", .warning),
        ("Waiting", "Waiting", .warning),
        ("执行异常", "异常", .error),
        ("执行出错", "异常", .error),
        ("任务已中断", "已中断", .error),
        ("Failed", "Failed", .error)
    ]

    public static func build(
        pinAppName: String,
        pinTitle: String,
        timelineItems: [DingPinWatchTimelineItem],
        bot: BotLive?
    ) -> FormattedPinDetailResult {
        let merged = mergeStructuredItems(
            timelineItems: timelineItems,
            recentEvents: bot?.recentEvents ?? [],
            pending: bot?.pending ?? []
        )
        let rawNotes = bot?.notes?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nonEmptyNotes = (rawNotes?.isEmpty == false) ? rawNotes : nil
        let botName = bot?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fallback = !botName.isEmpty ? botName : (pinAppName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Tally AI" : pinAppName.trimmingCharacters(in: .whitespacesAndNewlines))

        let effectiveItems: [DingPinWatchTimelineItem]
        let parsedLeading: String?
        if !merged.isEmpty {
            effectiveItems = merged
            parsedLeading = nil
        } else {
            let legacy = parseLegacyResult(bot?.result ?? "", fallbackHeadline: fallback)
            effectiveItems = legacy.leadingItems
            parsedLeading = legacy.leadingNote
        }

        let formatted = effectiveItems.map { item in
            formatItem(item: item, pinAppName: pinAppName, pinTitle: pinTitle, fallbackHeadline: fallback)
        }
        let collapsed = collapseConsecutiveDuplicates(formatted)
        let candidateNote = nonEmptyNotes ?? parsedLeading
        let summaryNote: String?
        if let note = candidateNote, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if collapsed.count == 1 && normalizeFingerprint(note) == normalizeFingerprint(collapsed[0].cleanedMarkdown) {
                summaryNote = nil
            } else {
                summaryNote = note
            }
        } else {
            summaryNote = nil
        }
        return FormattedPinDetailResult(summaryNote: summaryNote, entries: collapsed)
    }

    private static func effectiveTimestamps(_ list: [DingPinWatchTimelineItem]) -> [Int64] {
        var result = Array(repeating: Int64(0), count: list.count)
        var nextKnown: Int64 = Int64.max / 2
        for i in list.indices.reversed() {
            if let ts = list[i].timestampMs, ts > 0 {
                nextKnown = ts
                result[i] = ts
            } else {
                result[i] = nextKnown - 1
            }
        }
        var prevKnown: Int64 = 0
        for i in list.indices {
            if let ts = list[i].timestampMs, ts > 0 {
                prevKnown = ts
            } else if result[i] >= Int64.max / 4 && prevKnown > 0 {
                result[i] = prevKnown + 1
                prevKnown = result[i]
            }
        }
        return result
    }

    private static func mergeStructuredItems(
        timelineItems: [DingPinWatchTimelineItem],
        recentEvents: [DingPinWatchTimelineItem],
        pending: [DingPinWatchTimelineItem]
    ) -> [DingPinWatchTimelineItem] {
        if timelineItems.isEmpty && recentEvents.isEmpty && pending.isEmpty { return [] }
        var order: [String] = []
        var combined: [String: (item: DingPinWatchTimelineItem, ts: Int64)] = [:]

        func ingest(_ list: [DingPinWatchTimelineItem], forceUnread: Bool) {
            let tsList = effectiveTimestamps(list)
            for (idx, raw) in list.enumerated() {
                let item = forceUnread && raw.unread != true
                    ? DingPinWatchTimelineItem(
                        unread: true, timestampMs: raw.timestampMs, activity: raw.activity, evidence: raw.evidence,
                        id: raw.id, kind: raw.kind, timeText: raw.timeText, headline: raw.headline,
                        summary: raw.summary, markdown: raw.markdown, severity: raw.severity, imageBase64: raw.imageBase64
                    )
                    : raw
                let ts = tsList[idx]
                if let existing = combined[item.id] {
                    let prev = existing.item
                    let mergedUnread = (prev.unread == true) || (item.unread == true)
                    let richerMd = (item.markdown?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) ? item.markdown : prev.markdown
                    let richerImg = (item.imageBase64?.isEmpty == false) ? item.imageBase64 : prev.imageBase64
                    let richerSum = !item.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? item.summary : prev.summary
                    let merged = DingPinWatchTimelineItem(
                        unread: mergedUnread,
                        timestampMs: item.timestampMs ?? prev.timestampMs,
                        activity: item.activity ?? prev.activity,
                        evidence: item.evidence ?? prev.evidence,
                        id: item.id,
                        kind: item.kind,
                        timeText: item.timeText.isEmpty ? prev.timeText : item.timeText,
                        headline: item.headline.isEmpty ? prev.headline : item.headline,
                        summary: richerSum,
                        markdown: richerMd,
                        severity: item.severity,
                        imageBase64: richerImg
                    )
                    combined[item.id] = (merged, max(existing.ts, ts))
                } else {
                    order.append(item.id)
                    combined[item.id] = (item, ts)
                }
            }
        }

        ingest(timelineItems, forceUnread: false)
        ingest(recentEvents, forceUnread: false)
        ingest(pending, forceUnread: true)

        let entries = order.enumerated().compactMap { idx, id -> (idx: Int, item: DingPinWatchTimelineItem, ts: Int64)? in
            guard let pair = combined[id] else { return nil }
            return (idx, pair.item, pair.ts)
        }
        let hasRealTS = entries.contains { ($0.item.timestampMs ?? 0) > 0 }
        if hasRealTS {
            return entries.sorted { a, b in
                if a.ts != b.ts { return a.ts > b.ts }
                return a.idx > b.idx
            }.map(\.item)
        }
        return entries.reversed().map(\.item)
    }

    private static func parseLegacyResult(_ rawResult: String, fallbackHeadline: String) -> (leadingNote: String?, leadingItems: [DingPinWatchTimelineItem]) {
        let normalized = rawResult
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return (nil, []) }

        let regex = try? NSRegularExpression(pattern: #"^(\d{1,2}:\d{2}(?::\d{2})?)\s*[·•]\s*(.+)$"#)
        var leadingLines: [String] = []
        var items: [DingPinWatchTimelineItem] = []
        var currentTime: String?
        var currentRest: [String] = []

        func flushCurrent() {
            guard let timeStr = currentTime else { return }
            let fullText = currentRest.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            currentTime = nil
            currentRest = []
            guard !fullText.isEmpty else { return }

            let headline: String
            let body: String
            if let fullWidthRange = fullText.range(of: "\u{3000}") {
                headline = String(fullText[..<fullWidthRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                body = String(fullText[fullWidthRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if let nlRange = fullText.range(of: "\n") {
                headline = String(fullText[..<nlRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                body = String(fullText[nlRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                headline = fallbackHeadline
                body = fullText
            }
            let bodyFinal = body.isEmpty ? headline : body
            let lower = bodyFinal.lowercased()
            let severity: String
            if ["失败", "报错", "异常", "中断", "error", "fail"].contains(where: { lower.contains($0) }) {
                severity = "critical"
            } else if ["等待", "确认", "waiting", "approval"].contains(where: { lower.contains($0) }) {
                severity = "warning"
            } else {
                severity = "info"
            }
            items.append(DingPinWatchTimelineItem(
                unread: false,
                timestampMs: nil,
                id: "legacy-\(items.count)-\(timeStr)",
                kind: "rule",
                timeText: timeStr,
                headline: headline.isEmpty ? fallbackHeadline : headline,
                summary: bodyFinal,
                markdown: bodyFinal,
                severity: severity
            ))
        }

        for rawLine in normalized.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            let ns = trimmed as NSString
            if let match = regex?.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)),
               match.numberOfRanges >= 3 {
                flushCurrent()
                currentTime = ns.substring(with: match.range(at: 1))
                currentRest = [ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)]
            } else if currentTime != nil {
                if !trimmed.isEmpty { currentRest.append(trimmed) }
            } else if !trimmed.isEmpty {
                leadingLines.append(trimmed)
            }
        }
        flushCurrent()

        let leading = leadingLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (leading.isEmpty ? nil : leading, items.reversed())
    }

    private static func formatItem(
        item: DingPinWatchTimelineItem,
        pinAppName: String,
        pinTitle: String,
        fallbackHeadline: String
    ) -> FormattedTimelineEntry {
        if item.kind == "user" {
            let body = item.renderMarkdown
            return FormattedTimelineEntry(
                item: item,
                cleanedHeadline: item.headline.isEmpty ? fallbackHeadline : item.headline,
                cleanedMarkdown: body,
                previewText: MarkdownPlainText.strip(body),
                statusTag: nil,
                statusTone: .neutral,
                repeatCount: 1,
                isUnread: item.unread == true
            )
        }

        var headline = cleanHeadline(item.headline, summary: item.summary, fallback: fallbackHeadline)
        var body = item.renderMarkdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if body.hasPrefix("["), let closeIdx = body.firstIndex(of: "]") {
            let inner = String(body[body.index(after: body.startIndex)..<closeIdx]).trimmingCharacters(in: .whitespaces)
            let remainder = String(body[body.index(after: closeIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            let appLow = pinAppName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let matchesApp = !appLow.isEmpty && inner.lowercased().contains(appLow)
            let bilingual = inner.contains("(") && inner.contains(")")
            if inner.count <= 48 && (matchesApp || bilingual) && !remainder.isEmpty {
                body = remainder
            }
        }

        body = stripLeadingRedundantPrefix(body, prefix: pinAppName)
        body = stripLeadingRedundantPrefix(body, prefix: pinTitle)
        if !headline.isEmpty {
            body = stripLeadingRedundantPrefix(body, prefix: headline)
        }

        var statusTag: String?
        var statusTone = severityToTone(item.severity)
        let lines = body.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        let firstLine = lines.first.map(String.init) ?? body
        let tailLines = lines.count > 1 ? String(lines[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""

        let trimSet = CharacterSet(charactersIn: "·•-: ")
        for rule in statusRules {
            if let range = firstLine.range(of: rule.phrase, options: .caseInsensitive) {
                let distance = firstLine.distance(from: firstLine.startIndex, to: range.lowerBound)
                guard distance <= 40 else { break }
                let before = String(firstLine[..<range.lowerBound]).trimmingCharacters(in: trimSet)
                let after = String(firstLine[range.upperBound...]).trimmingCharacters(in: trimSet)
                let rest = [after, tailLines].filter { !$0.isEmpty }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if before.count <= 28 && !before.contains(" ") && !rest.isEmpty {
                    statusTag = rule.tag
                    if statusTone == .neutral { statusTone = rule.tone }
                    if !before.isEmpty && isTitleRedundant(headline, pinAppName: pinAppName, pinTitle: pinTitle) {
                        headline = before
                    }
                    body = rest
                } else if before.isEmpty && !rest.isEmpty {
                    statusTag = rule.tag
                    if statusTone == .neutral { statusTone = rule.tone }
                    body = rest
                }
                break
            }
        }

        if isTitleRedundant(headline, pinAppName: pinAppName, pinTitle: pinTitle),
           !fallbackHeadline.isEmpty,
           !isTitleRedundant(fallbackHeadline, pinAppName: pinAppName, pinTitle: pinTitle) {
            headline = fallbackHeadline
        }

        let finalBody = body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? item.renderMarkdown : body
        return FormattedTimelineEntry(
            item: item,
            cleanedHeadline: headline.isEmpty ? fallbackHeadline : headline,
            cleanedMarkdown: finalBody,
            previewText: MarkdownPlainText.strip(finalBody),
            statusTag: statusTag,
            statusTone: statusTone,
            repeatCount: 1,
            isUnread: item.unread == true
        )
    }

    private static func collapseConsecutiveDuplicates(_ entries: [FormattedTimelineEntry]) -> [FormattedTimelineEntry] {
        guard entries.count > 1 else { return entries }
        var out: [FormattedTimelineEntry] = []
        out.reserveCapacity(entries.count)
        for entry in entries {
            if let prev = out.last,
               entry.item.kind != "user",
               prev.item.kind != "user",
               (entry.item.imageBase64?.isEmpty ?? true),
               (prev.item.imageBase64?.isEmpty ?? true) {
                let prevFp = normalizeFingerprint(prev.cleanedMarkdown)
                let curFp = normalizeFingerprint(entry.cleanedMarkdown)
                if !prevFp.isEmpty && prevFp == curFp {
                    out[out.count - 1] = FormattedTimelineEntry(
                        item: prev.item,
                        cleanedHeadline: prev.cleanedHeadline,
                        cleanedMarkdown: prev.cleanedMarkdown,
                        previewText: prev.previewText,
                        statusTag: prev.statusTag,
                        statusTone: prev.statusTone,
                        repeatCount: prev.repeatCount + entry.repeatCount,
                        isUnread: prev.isUnread || entry.isUnread
                    )
                    continue
                }
            }
            out.append(entry)
        }
        return out
    }

    private static func stripLeadingRedundantPrefix(_ text: String, prefix: String) -> String {
        let p = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard p.count >= 2 else { return text }
        let trimmed = text.replacingOccurrences(of: #"^\s+"#, with: "", options: .regularExpression)
        let lowText = trimmed.lowercased()
        let lowPrefix = p.lowercased()
        var matchedCount = 0
        if lowText.hasPrefix(lowPrefix) {
            matchedCount = p.count
        } else if p.hasSuffix("..."), lowText.hasPrefix(String(lowPrefix.dropLast(3))) {
            matchedCount = p.count - 3
        } else if p.hasSuffix("…"), lowText.hasPrefix(String(lowPrefix.dropLast(1))) {
            matchedCount = p.count - 1
        } else if p.count >= 12 && lowText.hasPrefix(String(lowPrefix.prefix(12))) {
            if let dotsRange = trimmed.range(of: "..."),
               trimmed.distance(from: trimmed.startIndex, to: dotsRange.lowerBound) <= p.count {
                matchedCount = trimmed.distance(from: trimmed.startIndex, to: dotsRange.upperBound)
            } else if let ellipRange = trimmed.range(of: "…"),
                      trimmed.distance(from: trimmed.startIndex, to: ellipRange.lowerBound) <= p.count {
                matchedCount = trimmed.distance(from: trimmed.startIndex, to: ellipRange.upperBound)
            }
        }
        guard matchedCount > 0 && matchedCount < trimmed.count else { return text }
        let cutIdx = trimmed.index(trimmed.startIndex, offsetBy: matchedCount)
        let after = String(trimmed[cutIdx...])
        let sepRegex = try? NSRegularExpression(pattern: #"^\s*[·•:\-]+\s*(.+)$"#, options: .dotMatchesLineSeparators)
        let ns = after as NSString
        if let m = sepRegex?.firstMatch(in: after, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges >= 2 {
            return ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    private static func isTitleRedundant(_ candidate: String, pinAppName: String, pinTitle: String) -> Bool {
        let c = candidate.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if c.isEmpty { return true }
        let app = pinAppName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let title = pinTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if c == app || c == title { return true }
        if title.count >= 10 {
            let cNoDots = c.replacingOccurrences(of: "...", with: "").replacingOccurrences(of: "…", with: "").trimmingCharacters(in: .whitespaces)
            let tNoDots = title.replacingOccurrences(of: "...", with: "").replacingOccurrences(of: "…", with: "").trimmingCharacters(in: .whitespaces)
            if cNoDots.count >= 10 && (tNoDots.hasPrefix(cNoDots) || cNoDots.hasPrefix(tNoDots)) {
                return true
            }
        }
        return false
    }

    private static func cleanHeadline(_ headline: String, summary: String, fallback: String) -> String {
        let raw = headline.trimmingCharacters(in: .whitespacesAndNewlines)
        let sum = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let fb = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty { return fb.isEmpty ? "Tally AI" : fb }
        guard !sum.isEmpty else { return raw }
        if raw == sum { return fb.isEmpty ? raw : fb }
        for sep in [" · ", " - ", " "] {
            let suffix = sep + sum
            if raw.hasSuffix(suffix) {
                let prefix = String(raw.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !prefix.isEmpty { return prefix }
            }
        }
        return raw
    }

    private static func severityToTone(_ severity: String) -> TimelineStatusTone {
        switch severity.lowercased() {
        case "critical", "error": return .error
        case "warning": return .warning
        case "success": return .success
        default: return .neutral
        }
    }

    private static func normalizeFingerprint(_ text: String) -> String {
        MarkdownPlainText.strip(text).lowercased()
    }
}

public struct LiveWorkspaceState: Codable, Sendable {
    public let bot: BotLive?
    public let task, trigger, name: String
    public let endOnly, agent, shared: Bool
    public let prompt, suggestion, notes, evidence: String
    public let skills: [String]
    public let materials: [String: String]
    public let excluded: [String]
}

public struct DingPinWatchRuleState: Codable, Sendable {
    public let live: LiveWorkspaceState?
    public let focus: String?
    public let focusPaused: Bool?
    public let canUndoFocus: Bool?
    public let workspaceStatus: String?
    public let canSwitchListen: Bool?
    public let isReplying: Bool?
    public let analyzing: Bool?
    public let errorAnomalyEnabled: Bool
    public let awaitingConfirmationEnabled: Bool
    public let numericOrKeywordEnabled: Bool
    public let keyword: String
    public let idleCompletionEnabled: Bool
    public let aiVisionEnabled: Bool
    public let aiPrompt: String
    public let hasAnyActiveRule: Bool
    public let strategyPreset: String
    public let watchSkillName: String
    public let watchSkillAutoMatched: Bool
    public let categoryBadge: String
    public let availableWatchSkills: [DingPinSkillOption]
    public let watchQuickChips: [DingPinQuickChip]
    public let timelineItems: [DingPinWatchTimelineItem]
}

public struct DingPinListenMeta: Codable, Sendable {
    public let micEnabled: Bool
    public let autoAnswerEnabled: Bool
    public let activeModeId: String
    public let activeModeName: String
    public let availableModes: [DingPinSkillOption]
    public let quickChips: [DingPinQuickChip]
    public let capturedFrameCount: Int
}

struct FollowStatus: Codable, Sendable, Identifiable {
    let id, bundleID, appName, template: String
    let paused: Bool
    let canRequest: Bool?

    func matches(_ query: String) -> Bool {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty || [bundleID, appName, template].contains { $0.localizedCaseInsensitiveContains(text) }
    }
}

struct LayoutCapabilities: Codable, Equatable, Sendable {
    let protocolVersion: Int
    let supportsDedicatedDisplay, supportsMaximize: Bool
}

enum LayoutChoice: String { case original, maximize, dedicated, restore }

struct LayoutReport: Decodable {
    let protocolVersion, targetEpoch, clientRevision, stateRevision: Int
    let windowId: UInt32
    let layoutSessionId, requestId, bundleId, phase, result, effectiveMode, reason: String
    let maximizeActive, restorePending, allowControl, adjustable: Bool
    let blockedReason: String

    func isNewer(than previous: Self) -> Bool {
        layoutSessionId == previous.layoutSessionId && targetEpoch == previous.targetEpoch &&
            windowId == previous.windowId && bundleId == previous.bundleId && stateRevision > previous.stateRevision
    }
    var success: Bool { result == "applied" || result == "applied_limited" }
    func matches(_ choice: LayoutChoice) -> Bool {
        success && !restorePending && effectiveMode == (choice == .dedicated ? "dedicated" : "original") &&
            maximizeActive == (choice == .maximize)
    }
    var message: String {
        if restorePending { return "layout.restore" }
        if reason == "protocol_mismatch" { return "layout.update" }
        if phase == "user_overridden" { return "layout.overridden" }
        if blockedReason == "accessibility_required" { return "ws.adapt_perm" }
        if blockedReason == "fullscreen_window" || reason == "fullscreen_window" { return "ws.adapt_fullscreen" }
        if !allowControl { return "ws.adapt_readonly" }
        if !adjustable { return "layout.failed" }
        if !success { return "layout.failed" }
        return result == "applied_limited" ? "layout.limited" : ""
    }
}

public struct DingPinPinsSnapshotExt: Codable, Sendable {
    let windowLayout: LayoutCapabilities?
    let follows: [FollowStatus]?
    public let allowControl: Bool
    public let pins: [CompanionPinSummary]
    public let watchRules: [String: DingPinWatchRuleState]
    public let hostScreenLocked: Bool
    public let hostDisplayAsleep: Bool?
    public let keepAwakeActive: Bool
    public let wolMacAddress: String?
}

public struct DingPinThumbnailsExt: Codable, Sendable {
    public let thumbnails: [RemotePinThumbnail]
}

public struct DingPinListenStateExt: Codable, Sendable {
    public let activeListenPinId: String?
    public let listenSessions: [RemoteListenSessionSummary]
    public let listenMeta: [String: DingPinListenMeta]
}

public struct DingPinCandidateWindow: Codable, Identifiable, Hashable, Sendable {
    public let windowId: UInt32
    public let bundleId: String
    public let appName: String
    public let title: String
    public let iconBase64: String?
    public let alreadyPinned: Bool

    public var id: UInt32 { windowId }
}

public struct DingPinCandidatesExt: Codable, Sendable {
    public let windows: [DingPinCandidateWindow]
}

public struct DingPinPinCreatedExt: Codable, Sendable {
    public let pinId: String
}

public struct DingPinPrivacyStateExt: Codable, Sendable {
    public let privacyEnabled: Bool
    public let lockOnExit: Bool
    public let message: String
}

public struct DingPinAdaptState: Codable, Equatable, Sendable {
    public var pinId: String?
    public var bundleId: String
    public var profile: String
    public var splitPaneRatio: Double?
    public var recommendedGesturePreset: String
    public var adaptStatus: String?
    public var zoomSupported: Bool?
    public var recommendedSplitFocus: String?
    public var actualWindowWidth: Double?
    public var actualWindowHeight: Double?
    public var adaptReason: String?

    public init(
        pinId: String?,
        bundleId: String,
        profile: String,
        splitPaneRatio: Double?,
        recommendedGesturePreset: String,
        adaptStatus: String? = nil,
        zoomSupported: Bool? = nil,
        recommendedSplitFocus: String? = nil,
        actualWindowWidth: Double? = nil,
        actualWindowHeight: Double? = nil,
        adaptReason: String? = nil
    ) {
        self.pinId = pinId
        self.bundleId = bundleId
        self.profile = profile
        self.splitPaneRatio = splitPaneRatio
        self.recommendedGesturePreset = recommendedGesturePreset
        self.adaptStatus = adaptStatus
        self.zoomSupported = zoomSupported
        self.recommendedSplitFocus = recommendedSplitFocus
        self.actualWindowWidth = actualWindowWidth
        self.actualWindowHeight = actualWindowHeight
        self.adaptReason = adaptReason
    }

    public static let empty = DingPinAdaptState(
        pinId: nil,
        bundleId: "",
        profile: "generic",
        splitPaneRatio: nil,
        recommendedGesturePreset: "trackpad",
        adaptStatus: nil,
        zoomSupported: nil,
        recommendedSplitFocus: nil,
        actualWindowWidth: nil,
        actualWindowHeight: nil,
        adaptReason: nil
    )
}

/// A host can recommend right_chat for any window it cannot resize. Require a
/// real two-pane chat main window, and use logical points (not encoded pixels).
struct ChatPanes: Equatable {
    let width, height, ratio: Double

    init?(window: WindowTopologyItem?, adapt: DingPinAdaptState) {
        guard let window, window.kind == 0, window.parent_window_id == 0,
              window.id != DingPinLinkConstants.fullDesktopWindowID,
              window.width >= 680, window.height >= 400,
              window.bundle_id?.caseInsensitiveCompare(adapt.bundleId) == .orderedSame,
              adapt.recommendedSplitFocus == "right_chat", let split = adapt.splitPaneRatio,
              (0.2...0.55).contains(split) else { return nil }
        width = Double(window.width)
        height = Double(window.height)
        // Tencent sidebars stay roughly the same width even on a wide desktop.
        switch adapt.bundleId.lowercased() {
        case "com.tencent.xinwechat": ratio = min(split, 285 / width)
        case "com.tencent.weworkmac", "com.tencent.qq": ratio = min(split, 310 / width)
        default:
            guard adapt.profile == "chat" else { return nil }
            ratio = split
        }
    }

    func isConversationRow(x: Double, y: Double) -> Bool {
        x * width >= 68 && x < ratio && y * height >= 72 && (1 - y) * height > 12
    }
}

public struct DingPinTouchFeedback: Codable, Equatable, Sendable {
    public let windowId: UInt32?
    public let snapped: Bool
    public let controlLabel: String
    public let controlRole: String
    public let normX: Float
    public let normY: Float
    public let imeFocused: Bool
    public let isSecure: Bool?
    public let timestampMs: UInt64

    public var isSecureField: Bool { isSecure == true }

    func applies(to activeID: UInt32) -> Bool {
        activeID != 0 && (windowId == nil || windowId == activeID)
    }
}

struct HostVideoStats: Decodable, Equatable, Sendable {
    let windowId: UInt32
    let captureFps, encodeFps, encodeMs, writeFps, queueMs: Int
}

public struct VideoTelemetry: Equatable, Sendable {
    public var queueMs = 0
    public var resyncs = 0
    public var codec: String = "-"
    public var fps: Int = 0
    public var bitrateMbps: Double = 0
    public var width: Int = 0
    public var height: Int = 0
    public var actualWidth: Int = 0
    public var actualHeight: Int = 0
    public var decodedFrames: UInt64 = 0
}

public struct LinkQualityState: Equatable, Sendable {
    public let linkMode: String
    public let rttMs: UInt32
    public let remoteAddr: String
    let fastLAN: Bool
    let fastDirect: Bool

    public var isRelay: Bool {
        linkMode == "wan_relay" || linkMode == "relay"
    }

    init(linkMode: String = "", rttMs: UInt32 = 0, remoteAddr: String = "", previous: LinkQualityState? = nil) {
        self.linkMode = linkMode
        self.rttMs = rttMs
        self.remoteAddr = remoteAddr
        // Require a 12 ms recovery margin before returning to 60 fps. Sub-ms LAN RTT rounds to 0.
        fastLAN = linkMode == "lan" && rttMs < (previous?.fastLAN == true ? 65 : 53)
        let isDirectMode = linkMode == "lan" || linkMode == "wan_direct" || linkMode == "tailscale"
        fastDirect = isDirectMode && rttMs < (previous?.fastDirect == true ? 65 : 53)
    }
}

public enum SnugDensityPreset: String, CaseIterable, Identifiable, Sendable {
    case compact
    case standard
    case large

    public var id: String { rawValue }

    public var preferredBaseWidth: UInt32 {
        switch self {
        case .compact: return 375
        case .standard: return 430
        case .large: return 500
        }
    }

    public var labelKey: String {
        switch self {
        case .compact: return "snug.density_compact"
        case .standard: return "snug.density_standard"
        case .large: return "snug.density_large"
        }
    }

    public var percent: Int {
        switch self {
        case .compact: return 85
        case .standard: return 100
        case .large: return 125
        }
    }
}

public struct SnugViewportSpec: Equatable, Sendable {
    public var enabled: Bool = false
    public var canvasWidthPt: Float = 0
    public var canvasHeightPt: Float = 0
    public var densityScale: Float = 2
    public var isTablet: Bool = false
    public var densityPreset: SnugDensityPreset = .standard
    public var followRotation: Bool = true
    public var fontZoomSteps: Int = 2

    public var deviceKind: String { isTablet ? "tablet" : "phone" }

    public var effectiveDensityPercent: Int {
        max(75, min(150, densityPreset.percent))
    }

    public var preferredBaseWidth: UInt32 {
        let pct = Double(effectiveDensityPercent)
        if isTablet {
            let base = max(640.0, Double(canvasWidthPt) / 1.24)
            return UInt32(max(520, min(1440, Int((base * 100.0 / pct).rounded()))))
        }
        let isLandscape = canvasWidthPt > canvasHeightPt && canvasHeightPt > 0
        let ratio = isLandscape ? max(0.36, Double(canvasHeightPt) / Double(max(1, canvasWidthPt))) : 1.0
        let base = isLandscape ? max(760.0, 430.0 / ratio) : 430.0
        return UInt32(max(300, min(1440, Int((base * 100.0 / pct).rounded()))))
    }

    public init(
        enabled: Bool = true,
        canvasWidthPt: Float = 0,
        canvasHeightPt: Float = 0,
        densityScale: Float = 2,
        isTablet: Bool = false,
        densityPreset: SnugDensityPreset = .standard,
        followRotation: Bool = true,
        fontZoomSteps: Int = 2
    ) {
        self.enabled = enabled
        self.canvasWidthPt = canvasWidthPt
        self.canvasHeightPt = canvasHeightPt
        self.densityScale = densityScale
        self.isTablet = isTablet
        self.densityPreset = densityPreset
        self.followRotation = followRotation
        self.fontZoomSteps = fontZoomSteps
    }
}

public struct LinkDiagReportModel: Codable, Sendable, Equatable {
    public var ok: Bool
    public var error: String
    public var is_live_session: Bool
    public var path_trace: String
    public var host_name: String
    public var host_os: String
    public var link_mode: String
    public var transport_protocol: String
    public var remote_addr: String
    public var is_ipv6: Bool
    public var local_has_ipv6: Bool
    public var local_tun_detected: Bool
    public var local_tun_interface: String
    public var local_proxy_detected: Bool
    public var local_proxy_detail: String
    public var local_nat_type: String
    public var remote_nat_type: String
    public var remote_has_ipv6: Bool
    public var remote_has_public_ipv4: Bool
    public var remote_tun_detected: Bool
    public var remote_tun_interface: String
    public var remote_proxy_detected: Bool
    public var remote_proxy_detail: String
    public var same_lan_subnet_missed: Bool
    public var candidate_paths_count: UInt32
    public var rtt_min_ms: UInt32
    public var rtt_avg_ms: UInt32
    public var rtt_max_ms: UInt32
    public var jitter_ms: UInt32
    public var loss_percent: Double
    public var handshake_ms: UInt32
    public var downlink_mbps: Double
    public var probe_supported: Bool
    public var host_target_fps: UInt32
    public var host_dynamic_res: Bool
    public var host_screen_perm_ok: Bool
    public var host_input_perm_ok: Bool
    public var host_active_streams: UInt32

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        error = try c.decodeIfPresent(String.self, forKey: .error) ?? ""
        is_live_session = try c.decodeIfPresent(Bool.self, forKey: .is_live_session) ?? false
        path_trace = try c.decodeIfPresent(String.self, forKey: .path_trace) ?? ""
        host_name = try c.decodeIfPresent(String.self, forKey: .host_name) ?? ""
        host_os = try c.decodeIfPresent(String.self, forKey: .host_os) ?? ""
        link_mode = try c.decodeIfPresent(String.self, forKey: .link_mode) ?? ""
        transport_protocol = try c.decodeIfPresent(String.self, forKey: .transport_protocol) ?? ""
        remote_addr = try c.decodeIfPresent(String.self, forKey: .remote_addr) ?? ""
        is_ipv6 = try c.decodeIfPresent(Bool.self, forKey: .is_ipv6) ?? false
        local_has_ipv6 = try c.decodeIfPresent(Bool.self, forKey: .local_has_ipv6) ?? false
        local_tun_detected = try c.decodeIfPresent(Bool.self, forKey: .local_tun_detected) ?? false
        local_tun_interface = try c.decodeIfPresent(String.self, forKey: .local_tun_interface) ?? ""
        local_proxy_detected = try c.decodeIfPresent(Bool.self, forKey: .local_proxy_detected) ?? false
        local_proxy_detail = try c.decodeIfPresent(String.self, forKey: .local_proxy_detail) ?? ""
        local_nat_type = try c.decodeIfPresent(String.self, forKey: .local_nat_type) ?? "unknown"
        remote_nat_type = try c.decodeIfPresent(String.self, forKey: .remote_nat_type) ?? "unknown"
        remote_has_ipv6 = try c.decodeIfPresent(Bool.self, forKey: .remote_has_ipv6) ?? false
        remote_has_public_ipv4 = try c.decodeIfPresent(Bool.self, forKey: .remote_has_public_ipv4) ?? false
        remote_tun_detected = try c.decodeIfPresent(Bool.self, forKey: .remote_tun_detected) ?? false
        remote_tun_interface = try c.decodeIfPresent(String.self, forKey: .remote_tun_interface) ?? ""
        remote_proxy_detected = try c.decodeIfPresent(Bool.self, forKey: .remote_proxy_detected) ?? false
        remote_proxy_detail = try c.decodeIfPresent(String.self, forKey: .remote_proxy_detail) ?? ""
        same_lan_subnet_missed = try c.decodeIfPresent(Bool.self, forKey: .same_lan_subnet_missed) ?? false
        candidate_paths_count = try c.decodeIfPresent(UInt32.self, forKey: .candidate_paths_count) ?? 0
        rtt_min_ms = try c.decodeIfPresent(UInt32.self, forKey: .rtt_min_ms) ?? 0
        rtt_avg_ms = try c.decodeIfPresent(UInt32.self, forKey: .rtt_avg_ms) ?? 0
        rtt_max_ms = try c.decodeIfPresent(UInt32.self, forKey: .rtt_max_ms) ?? 0
        jitter_ms = try c.decodeIfPresent(UInt32.self, forKey: .jitter_ms) ?? 0
        loss_percent = try c.decodeIfPresent(Double.self, forKey: .loss_percent) ?? 0
        handshake_ms = try c.decodeIfPresent(UInt32.self, forKey: .handshake_ms) ?? 0
        downlink_mbps = try c.decodeIfPresent(Double.self, forKey: .downlink_mbps) ?? 0
        probe_supported = try c.decodeIfPresent(Bool.self, forKey: .probe_supported) ?? true
        host_target_fps = try c.decodeIfPresent(UInt32.self, forKey: .host_target_fps) ?? 45
        host_dynamic_res = try c.decodeIfPresent(Bool.self, forKey: .host_dynamic_res) ?? true
        host_screen_perm_ok = try c.decodeIfPresent(Bool.self, forKey: .host_screen_perm_ok) ?? true
        host_input_perm_ok = try c.decodeIfPresent(Bool.self, forKey: .host_input_perm_ok) ?? true
        host_active_streams = try c.decodeIfPresent(UInt32.self, forKey: .host_active_streams) ?? 0
    }
}

public enum ConnectionStageState: String, Equatable, Sendable {
    case pending
    case active
    case success
    case skipped
    case failed
    case requiresPro

    public static func fromWire(_ raw: String) -> ConnectionStageState {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "active": return .active
        case "ok", "success": return .success
        case "skipped": return .skipped
        case "failed": return .failed
        case "requires_pro": return .requiresPro
        default: return .pending
        }
    }
}

public enum CloudConnectFailureKind: String, Sendable, Equatable {
    case none
    case hostOffline
    case hostFrozen
    case relayLeaseFailed
    case sessionFailed
}

public enum RelayRequiresProResolution: Equatable, Sendable {
    case showProUpgrade(RelayProPromptState)
    case showError(reasonKey: String, markHostOffline: Bool)
}

public enum ConnectionFailurePolicy {
    public static func classifyCloudError(
        httpCode: Int,
        responseBody: String,
        matchedHostOnline: Bool,
        isRelayLease: Bool
    ) -> CloudConnectFailureKind {
        let signal = extractErrorSignal(responseBody)
        if signal.contains("host_offline")
            || signal.contains("device_offline")
            || signal.contains("not_online")
            || signal.contains("relay_host_unavailable")
            || signal.contains("offline")
            || (!matchedHostOnline && [403, 404, 409, 410, 422, 503].contains(httpCode)) {
            return .hostOffline
        }
        if signal.contains("frozen") || signal.contains("suspended") || signal.contains("quota") {
            return .hostFrozen
        }
        return isRelayLease ? .relayLeaseFailed : .sessionFailed
    }

    private static func extractErrorSignal(_ responseBody: String) -> String {
        let trimmed = responseBody.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        var parts: [String] = []
        if let data = trimmed.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for key in ["code", "error", "message"] {
                if let val = obj[key] as? String, !val.isEmpty {
                    parts.append(val)
                }
            }
            if let detailStr = obj["detail"] as? String, !detailStr.isEmpty {
                parts.append(detailStr)
            } else if let detailObj = obj["detail"] as? [String: Any] {
                for key in ["code", "error", "message"] {
                    if let val = detailObj[key] as? String, !val.isEmpty {
                        parts.append(val)
                    }
                }
            }
        }
        if !parts.isEmpty {
            return parts.joined(separator: " ").lowercased()
        }
        return trimmed.lowercased()
    }

    public static func resolveRelayRequiresPro(
        rawReason: String,
        isAlreadyPro: Bool,
        cloudFailure: CloudConnectFailureKind,
        probeOnline: Bool?,
        deviceID: String,
        targetLabel: String
    ) -> RelayRequiresProResolution? {
        guard let prompt = RelayProPromptState.parse(
            fromFailureReason: rawReason,
            deviceID: deviceID,
            targetLabel: targetLabel
        ) else {
            return nil
        }
        if !isAlreadyPro && cloudFailure != .hostOffline {
            return .showProUpgrade(prompt)
        }
        if cloudFailure == .hostOffline || probeOnline == false {
            return .showError(reasonKey: "conn.error_host_offline", markHostOffline: true)
        }
        return .showError(reasonKey: "conn.error_pro_relay_unavailable", markHostOffline: false)
    }

    public static func classifyConnectionFailureKey(
        rawReason: String,
        cloudFailure: CloudConnectFailureKind = .none,
        hasSavedPin: Bool = false,
        isLanPairing: Bool = false,
        localizedBadCodeOrPin: String = "",
        localizedRateLimited: String = ""
    ) -> String {
        let lowered = rawReason.lowercased()
        let authRejected = rawReason.contains("设备代码不存在或访问密码错误")
            || (!localizedBadCodeOrPin.isEmpty && rawReason.contains(localizedBadCodeOrPin))
            || lowered.contains("invalid pin")
            || lowered.contains("wrong pin")
        let rateLimited = rawReason.contains("尝试次数过多")
            || (!localizedRateLimited.isEmpty && rawReason.contains(localizedRateLimited))
            || lowered.contains("too many attempts")
            || lowered.contains("rate limit")
        if lowered.contains("host_offline") {
            return "conn.error_host_offline"
        }
        if lowered.contains("tailscale unavailable") {
            return "connection.tailscale_enable_phone"
        }
        if lowered.contains("invalid tailscale address") {
            return "connection.tailscale_invalid"
        }
        if lowered.contains("select tailscale") {
            return "connection.select_tailscale"
        }
        if rateLimited {
            return "home.error_rate_limited"
        }
        if authRejected && cloudFailure == .hostOffline && !hasSavedPin {
            return "conn.error_host_offline"
        }
        if authRejected {
            return "home.error_bad_code_or_pin"
        }
        if isLanPairing {
            return "pair.lan_failed"
        }
        return "pair.connection_failed"
    }
}

public struct ConnectionProgressState: Equatable, Sendable {
    public var targetLabel: String
    public var resolve: ConnectionStageState = .pending
    public var lan: ConnectionStageState = .pending
    public var p2p: ConnectionStageState = .pending
    public var relay: ConnectionStageState = .pending
    public var localNat: String = ""
    public var remoteNat: String = ""
    public var detail: String = ""

    public init(targetLabel: String = "") {
        self.targetLabel = targetLabel
    }

    public func applyingProgressLine(_ raw: String, isAlreadyPro: Bool = false) -> ConnectionProgressState {
        let stripped = raw.hasPrefix("progress|") ? String(raw.dropFirst("progress|".count)) : raw
        let fields = Self.parsePipeFields(stripped)
        let stage = (fields["stage"] ?? "").lowercased()
        let parsedState = ConnectionStageState.fromWire(fields["state"] ?? "")
        let state: ConnectionStageState = (stage == "relay" && parsedState == .requiresPro && isAlreadyPro)
            ? .failed
            : parsedState
        var next = self
        if let v = fields["local_nat"], !v.isEmpty { next.localNat = v }
        if let v = fields["remote_nat"], !v.isEmpty { next.remoteNat = v }
        if let v = fields["detail"], !v.isEmpty { next.detail = v }
        switch stage {
        case "resolve": next.resolve = state
        case "lan": next.lan = state
        case "p2p": next.p2p = state
        case "relay": next.relay = state
        default: break
        }
        return next
    }

    public static func parsePipeFields(_ body: String) -> [String: String] {
        var result: [String: String] = [:]
        for part in body.split(separator: "|") {
            guard let eq = part.firstIndex(of: "=") else { continue }
            let key = String(part[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines)
            let val = String(part[part.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty {
                result[key] = val
            }
        }
        return result
    }
}

public struct RelayProPromptState: Equatable, Sendable {
    public let deviceID: String
    public let targetLabel: String
    public let localNat: String
    public let remoteNat: String

    public static func parse(fromFailureReason rawReason: String, deviceID: String, targetLabel: String) -> RelayProPromptState? {
        guard rawReason.hasPrefix("relay_requires_pro") else { return nil }
        var rest = String(rawReason.dropFirst("relay_requires_pro".count))
        if rest.hasPrefix("|") { rest.removeFirst() }
        let fields = ConnectionProgressState.parsePipeFields(rest)
        return RelayProPromptState(
            deviceID: deviceID,
            targetLabel: targetLabel,
            localNat: fields["local_nat"] ?? "",
            remoteNat: fields["remote_nat"] ?? ""
        )
    }
}
