import CryptoKit
import Darwin
import Foundation

public enum CompanionAddressKind: String, Codable, Sendable {
    case tailscale
    case lan

    public var displayLabel: String {
        switch self {
        case .tailscale: return "Tailscale 加密"
        case .lan: return "局域网 Wi-Fi"
        }
    }
}

public struct CompanionNetworkAddress: Identifiable, Codable, Sendable, Equatable {
    public var id: String { "\(kind.rawValue)-\(interfaceName)-\(ip)" }
    public let kind: CompanionAddressKind
    public let interfaceName: String
    public let ip: String

    public init(kind: CompanionAddressKind, interfaceName: String, ip: String) {
        self.kind = kind
        self.interfaceName = interfaceName
        self.ip = ip
    }
}

/// Discovers Tailscale (`100.64.0.0/10`) and physical LAN (`en*`) IPv4 addresses while
/// actively skipping loopback, link-local, and proxy Fake-IP ranges (`198.18.0.0/15`).
public enum CompanionNetworkInspector {
    public static func parseIPv4HostOrder(_ ip: String) -> UInt32? {
        var addr = in_addr()
        let cleaned = normalizeRemoteHost(ip)
        guard inet_pton(AF_INET, cleaned, &addr) == 1 else { return nil }
        return UInt32(bigEndian: addr.s_addr)
    }

    public static func isTailscaleIPv4(_ ip: String) -> Bool {
        guard let hostOrder = parseIPv4HostOrder(ip) else { return false }
        return (hostOrder & 0xFFC0_0000) == 0x6440_0000 // 100.64.0.0/10
    }

    public static func isFakeProxyIPv4(_ ip: String) -> Bool {
        guard let hostOrder = parseIPv4HostOrder(ip) else { return false }
        return (hostOrder & 0xFFFE_0000) == 0xC612_0000 // 198.18.0.0/15
    }

    public static func isTailnetOrLoopback(remoteHost: String) -> Bool {
        let normalized = normalizeRemoteHost(remoteHost)
        if normalized == "::1" || normalized == "localhost" {
            return true
        }
        if let hostOrder = parseIPv4HostOrder(normalized) {
            let isLoopback = (hostOrder >> 24) == 127
            let isTailnet = (hostOrder & 0xFFC0_0000) == 0x6440_0000
            return isLoopback || isTailnet
        }
        return false
    }

    public static func normalizeRemoteHost(_ raw: String) -> String {
        var host = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let pctIdx = host.firstIndex(of: "%") {
            host = String(host[..<pctIdx])
        }
        if host.hasPrefix("::ffff:") {
            host = String(host.dropFirst("::ffff:".count))
        }
        if host.hasPrefix("["), host.hasSuffix("]"), host.count > 2 {
            host = String(host.dropFirst().dropLast())
        }
        return host
    }

    public static func isVirtualNetworkInterface(_ name: String) -> Bool {
        let lower = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.hasPrefix("utun")
            || lower.hasPrefix("tun")
            || lower.hasPrefix("tap")
            || lower.hasPrefix("ppp")
            || lower.hasPrefix("ipsec")
            || lower.hasPrefix("wg")
            || lower.hasPrefix("bridge")
            || lower.hasPrefix("awdl")
            || lower.hasPrefix("llw")
            || lower.hasPrefix("vmnet")
            || lower.hasPrefix("docker")
            || lower.hasPrefix("veth")
    }

    public static func selectBestAddresses(from interfaces: [(name: String, ip: String)]) -> [CompanionNetworkAddress] {
        var tailscaleList: [CompanionNetworkAddress] = []
        var lanPreferred: [CompanionNetworkAddress] = []
        var lanOther: [CompanionNetworkAddress] = []
        var seenIPs: Set<String> = []

        for entry in interfaces {
            let ip = entry.ip.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !ip.isEmpty, seenIPs.insert(ip).inserted else { continue }
            guard let hostOrder = parseIPv4HostOrder(ip) else { continue }

            let firstOctet = hostOrder >> 24
            if firstOctet == 127 || firstOctet == 0 {
                continue
            }
            if ip.hasPrefix("169.254.") || isFakeProxyIPv4(ip) {
                continue
            }

            if isTailscaleIPv4(ip) {
                tailscaleList.append(CompanionNetworkAddress(kind: .tailscale, interfaceName: entry.name, ip: ip))
            } else if isVirtualNetworkInterface(entry.name) {
                continue
            } else if entry.name.hasPrefix("en") {
                lanPreferred.append(CompanionNetworkAddress(kind: .lan, interfaceName: entry.name, ip: ip))
            } else {
                lanOther.append(CompanionNetworkAddress(kind: .lan, interfaceName: entry.name, ip: ip))
            }
        }

        lanPreferred.sort { lhs, rhs in
            let lNum = Int(lhs.interfaceName.dropFirst(2)) ?? 99
            let rNum = Int(rhs.interfaceName.dropFirst(2)) ?? 99
            return lNum < rNum
        }

        return tailscaleList + lanPreferred + lanOther
    }

    public static func discoverLocalAddresses() -> [CompanionNetworkAddress] {
        var interfaces: [(name: String, ip: String)] = []
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(first) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let ifa = cursor {
            defer { cursor = ifa.pointee.ifa_next }
            guard let sa = ifa.pointee.ifa_addr,
                  sa.pointee.sa_family == UInt8(AF_INET),
                  (ifa.pointee.ifa_flags & UInt32(IFF_UP)) != 0
            else {
                continue
            }
            var addr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            inet_ntop(AF_INET, &addr, &buf, socklen_t(INET_ADDRSTRLEN))
            let name = String(cString: ifa.pointee.ifa_name)
            let ipLen = buf.firstIndex(of: 0) ?? buf.count
            let ip = String(decoding: buf.prefix(ipLen).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            interfaces.append((name: name, ip: ip))
        }

        return selectBestAddresses(from: interfaces)
    }
}

/// Per-source IP token bucket limiter protecting the local companion server.
public struct CompanionRateLimiter: Sendable {
    public let perSecond: Double
    public let burst: Double
    private var buckets: [String: (tokens: Double, updatedAt: TimeInterval)] = [:]

    public init(perSecond: Double = 60.0, burst: Double = 120.0) {
        self.perSecond = max(1.0, perSecond)
        self.burst = max(1.0, burst)
    }

    public mutating func allow(key: String, now: TimeInterval) -> Bool {
        if buckets.count > 512 {
            buckets = buckets.filter { now - $0.value.updatedAt < 60.0 }
        }
        var bucket = buckets[key] ?? (burst, now)
        let elapsed = max(0.0, now - bucket.updatedAt)
        bucket.tokens = min(burst, bucket.tokens + elapsed * perSecond)
        bucket.updatedAt = now
        let permitted = bucket.tokens >= 1.0
        if permitted {
            bucket.tokens -= 1.0
        }
        buckets[key] = bucket
        return permitted
    }
}

/// Issues and validates short-lived single-use challenge tokens when `CommandSafetyGuard`
/// intercepts a destructive command from mobile remote control.
public struct CompanionSafetyChallengeStore: Sendable {
    public struct PendingChallenge: Sendable, Equatable {
        public let challengeID: String
        public let pinID: UUID
        public let commandText: String
        public let reasonSummary: String
        public let expiresAt: TimeInterval
    }

    public let ttlSeconds: TimeInterval
    private var challenges: [String: PendingChallenge] = [:]

    public init(ttlSeconds: TimeInterval = 15.0) {
        self.ttlSeconds = max(1.0, ttlSeconds)
    }

    public mutating func issue(
        pinID: UUID,
        commandText: String,
        reasonSummary: String,
        now: TimeInterval
    ) -> PendingChallenge {
        pruneExpired(now: now)
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let entry = PendingChallenge(
            challengeID: token,
            pinID: pinID,
            commandText: commandText,
            reasonSummary: reasonSummary,
            expiresAt: now + ttlSeconds
        )
        challenges[token] = entry
        return entry
    }

    public mutating func consume(
        challengeID: String,
        pinID: UUID,
        commandText: String,
        now: TimeInterval
    ) -> Bool {
        pruneExpired(now: now)
        guard let existing = challenges[challengeID],
              existing.pinID == pinID,
              existing.commandText == commandText,
              existing.expiresAt >= now
        else {
            return false
        }
        challenges.removeValue(forKey: challengeID)
        return true
    }

    private mutating func pruneExpired(now: TimeInterval) {
        challenges = challenges.filter { $0.value.expiresAt >= now }
    }
}

public enum CompanionPresetKind: String, Codable, Sendable {
    case quickCommand
    case sendText
    case specialKey
    case browserRefresh
}

public struct CompanionQuickPreset: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let label: String
    public let kind: CompanionPresetKind
    public let payload: String
    public let prominent: Bool

    public init(
        id: String,
        label: String,
        kind: CompanionPresetKind,
        payload: String,
        prominent: Bool = false
    ) {
        self.id = id
        self.label = label
        self.kind = kind
        self.payload = payload
        self.prominent = prominent
    }

    public static func adaptedPresets(for profile: AppContextProfile) -> [CompanionQuickPreset] {
        switch profile {
        case .terminal:
            return [
                CompanionQuickPreset(id: "yes", label: "批准 y", kind: .quickCommand, payload: "approveYes", prominent: true),
                CompanionQuickPreset(id: "no", label: "拒绝 n", kind: .quickCommand, payload: "rejectNo"),
                CompanionQuickPreset(id: "ctrlc", label: "中止 ^C", kind: .quickCommand, payload: "interruptCtrlC"),
                CompanionQuickPreset(id: "ret", label: "回车 ↵", kind: .specialKey, payload: RemoteSpecialKey.returnKey.rawValue),
                CompanionQuickPreset(id: "esc", label: "Esc", kind: .specialKey, payload: RemoteSpecialKey.escape.rawValue),
                CompanionQuickPreset(id: "up", label: "↑", kind: .specialKey, payload: RemoteSpecialKey.up.rawValue),
                CompanionQuickPreset(id: "down", label: "↓", kind: .specialKey, payload: RemoteSpecialKey.down.rawValue),
                CompanionQuickPreset(id: "tab", label: "Tab", kind: .specialKey, payload: RemoteSpecialKey.tab.rawValue)
            ]
        case .chat:
            return [
                CompanionQuickPreset(id: "reply_ok", label: "收到马上看", kind: .sendText, payload: "收到，马上看", prominent: true),
                CompanionQuickPreset(id: "reply_later", label: "稍后处理", kind: .sendText, payload: "好的，稍后处理"),
                CompanionQuickPreset(id: "reply_done", label: "已完成", kind: .sendText, payload: "已完成"),
                CompanionQuickPreset(id: "ret", label: "发送 ↵", kind: .specialKey, payload: RemoteSpecialKey.returnKey.rawValue),
                CompanionQuickPreset(id: "esc", label: "Esc", kind: .specialKey, payload: RemoteSpecialKey.escape.rawValue)
            ]
        case .browser:
            return [
                CompanionQuickPreset(id: "refresh", label: "刷新页面", kind: .browserRefresh, payload: "", prominent: true),
                CompanionQuickPreset(id: "back", label: "后退", kind: .specialKey, payload: RemoteSpecialKey.browserBack.rawValue),
                CompanionQuickPreset(id: "ret", label: "回车 ↵", kind: .specialKey, payload: RemoteSpecialKey.returnKey.rawValue),
                CompanionQuickPreset(id: "esc", label: "Esc", kind: .specialKey, payload: RemoteSpecialKey.escape.rawValue)
            ]
        case .ide:
            return [
                CompanionQuickPreset(id: "yes", label: "批准 y", kind: .quickCommand, payload: "approveYes", prominent: true),
                CompanionQuickPreset(id: "ctrlc", label: "中止 ^C", kind: .quickCommand, payload: "interruptCtrlC"),
                CompanionQuickPreset(id: "ret", label: "回车 ↵", kind: .specialKey, payload: RemoteSpecialKey.returnKey.rawValue),
                CompanionQuickPreset(id: "esc", label: "Esc", kind: .specialKey, payload: RemoteSpecialKey.escape.rawValue),
                CompanionQuickPreset(id: "undo", label: "⌘Z", kind: .specialKey, payload: RemoteSpecialKey.cmdZ.rawValue)
            ]
        case .media:
            return [
                CompanionQuickPreset(id: "play", label: "播放 / 暂停", kind: .specialKey, payload: RemoteSpecialKey.space.rawValue, prominent: true),
                CompanionQuickPreset(id: "left", label: "后退 5s", kind: .specialKey, payload: RemoteSpecialKey.left.rawValue),
                CompanionQuickPreset(id: "right", label: "前进 5s", kind: .specialKey, payload: RemoteSpecialKey.right.rawValue),
                CompanionQuickPreset(id: "esc", label: "Esc", kind: .specialKey, payload: RemoteSpecialKey.escape.rawValue)
            ]
        case .generic:
            return [
                CompanionQuickPreset(id: "ret", label: "回车 ↵", kind: .specialKey, payload: RemoteSpecialKey.returnKey.rawValue, prominent: true),
                CompanionQuickPreset(id: "esc", label: "Esc", kind: .specialKey, payload: RemoteSpecialKey.escape.rawValue),
                CompanionQuickPreset(id: "tab", label: "Tab", kind: .specialKey, payload: RemoteSpecialKey.tab.rawValue),
                CompanionQuickPreset(id: "undo", label: "⌘Z", kind: .specialKey, payload: RemoteSpecialKey.cmdZ.rawValue)
            ]
        }
    }
}

public struct CompanionPinSummary: Codable, Sendable, Equatable {
    public let id: String
    public let appName: String
    public let title: String
    public let bundleID: String
    public let profile: String
    public let profileLabel: String
    public let stateLabel: String
    public let ocrSummary: String
    public let alertHeadline: String?
    public let isReflowed: Bool
    public let aspectRatio: Double
    public let supportsReflow: Bool
    public let sourceKind: String
    public let isFullDesktop: Bool
    public let quickPresets: [CompanionQuickPreset]
    public let isWatching: Bool
    public let isListening: Bool
    public let unreadAlertCount: Int
    public let alertSeverity: String?
    public let alertSummary: String?
    public let iconBase64: String?
    public let windowId: UInt32?

    public init(
        id: String,
        appName: String,
        title: String,
        bundleID: String,
        profile: String,
        profileLabel: String,
        stateLabel: String,
        ocrSummary: String,
        alertHeadline: String?,
        isReflowed: Bool,
        aspectRatio: Double,
        supportsReflow: Bool,
        sourceKind: String = "window",
        isFullDesktop: Bool = false,
        quickPresets: [CompanionQuickPreset] = [],
        isWatching: Bool = false,
        isListening: Bool = false,
        unreadAlertCount: Int = 0,
        alertSeverity: String? = nil,
        alertSummary: String? = nil,
        iconBase64: String? = nil,
        windowId: UInt32? = nil
    ) {
        self.id = id
        self.appName = appName
        self.title = title
        self.bundleID = bundleID
        self.profile = profile
        self.profileLabel = profileLabel
        self.stateLabel = stateLabel
        self.ocrSummary = ocrSummary
        self.alertHeadline = alertHeadline
        self.isReflowed = isReflowed
        self.aspectRatio = aspectRatio
        self.supportsReflow = supportsReflow
        self.sourceKind = sourceKind
        self.isFullDesktop = isFullDesktop
        self.quickPresets = quickPresets
        self.isWatching = isWatching
        self.isListening = isListening
        self.unreadAlertCount = unreadAlertCount
        self.alertSeverity = alertSeverity
        self.alertSummary = alertSummary
        self.iconBase64 = iconBase64
        self.windowId = windowId
    }

    private enum CodingKeys: String, CodingKey {
        case id, appName, title, bundleID, profile, profileLabel, stateLabel, ocrSummary
        case alertHeadline, isReflowed, aspectRatio, supportsReflow, sourceKind, isFullDesktop, quickPresets
        case isWatching, isListening, unreadAlertCount, alertSeverity, alertSummary, iconBase64, windowId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        appName = try c.decode(String.self, forKey: .appName)
        title = try c.decode(String.self, forKey: .title)
        bundleID = try c.decode(String.self, forKey: .bundleID)
        profile = try c.decode(String.self, forKey: .profile)
        profileLabel = try c.decode(String.self, forKey: .profileLabel)
        stateLabel = try c.decode(String.self, forKey: .stateLabel)
        ocrSummary = try c.decode(String.self, forKey: .ocrSummary)
        alertHeadline = try c.decodeIfPresent(String.self, forKey: .alertHeadline)
        isReflowed = try c.decode(Bool.self, forKey: .isReflowed)
        aspectRatio = try c.decode(Double.self, forKey: .aspectRatio)
        supportsReflow = try c.decode(Bool.self, forKey: .supportsReflow)
        sourceKind = try c.decodeIfPresent(String.self, forKey: .sourceKind) ?? "window"
        isFullDesktop = try c.decodeIfPresent(Bool.self, forKey: .isFullDesktop) ?? false
        quickPresets = try c.decodeIfPresent([CompanionQuickPreset].self, forKey: .quickPresets) ?? []
        isWatching = try c.decodeIfPresent(Bool.self, forKey: .isWatching) ?? false
        isListening = try c.decodeIfPresent(Bool.self, forKey: .isListening) ?? false
        unreadAlertCount = try c.decodeIfPresent(Int.self, forKey: .unreadAlertCount) ?? 0
        alertSeverity = try c.decodeIfPresent(String.self, forKey: .alertSeverity)
        alertSummary = try c.decodeIfPresent(String.self, forKey: .alertSummary)
        iconBase64 = try c.decodeIfPresent(String.self, forKey: .iconBase64)
        windowId = try c.decodeIfPresent(UInt32.self, forKey: .windowId)
    }
}

public struct CompanionPinsResponse: Codable, Sendable, Equatable {
    public let allowControl: Bool
    public let pins: [CompanionPinSummary]

    public init(allowControl: Bool, pins: [CompanionPinSummary]) {
        self.allowControl = allowControl
        self.pins = pins
    }
}

public struct CompanionClickRequest: Codable, Sendable, Equatable {
    public let nx: Double
    public let ny: Double
    public let clickCount: Int?
    public let rightClick: Bool?

    public init(nx: Double, ny: Double, clickCount: Int? = 1, rightClick: Bool? = false) {
        self.nx = nx
        self.ny = ny
        self.clickCount = clickCount
        self.rightClick = rightClick
    }
}

public struct CompanionScrollRequest: Codable, Sendable, Equatable {
    public let nx: Double
    public let ny: Double
    public let deltaX: Int32
    public let deltaY: Int32

    public init(nx: Double, ny: Double, deltaX: Int32, deltaY: Int32) {
        self.nx = nx
        self.ny = ny
        self.deltaX = deltaX
        self.deltaY = deltaY
    }
}

public struct CompanionDragRequest: Codable, Sendable, Equatable {
    public let fromNx: Double
    public let fromNy: Double
    public let toNx: Double
    public let toNy: Double

    public init(fromNx: Double, fromNy: Double, toNx: Double, toNy: Double) {
        self.fromNx = fromNx
        self.fromNy = fromNy
        self.toNx = toNx
        self.toNy = toNy
    }
}

public struct CompanionActionRequest: Codable, Sendable, Equatable {
    public let kind: CompanionPresetKind
    public let payload: String
    public let pressReturn: Bool?
    public let challengeId: String?

    public init(
        kind: CompanionPresetKind,
        payload: String,
        pressReturn: Bool? = true,
        challengeId: String? = nil
    ) {
        self.kind = kind
        self.payload = payload
        self.pressReturn = pressReturn
        self.challengeId = challengeId
    }
}

public struct CompanionReflowRequest: Codable, Sendable, Equatable {
    public let enabled: Bool
    public let targetWidth: Double?
    public let targetHeight: Double?

    public init(enabled: Bool, targetWidth: Double? = nil, targetHeight: Double? = nil) {
        self.enabled = enabled
        self.targetWidth = targetWidth
        self.targetHeight = targetHeight
    }
}

public struct CompanionActionResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let message: String
    public let blockedHighRisk: Bool?
    public let challengeId: String?
    public let matchedRules: [String]?
    public let actualWidth: Double?
    public let actualHeight: Double?

    public init(
        ok: Bool,
        message: String,
        blockedHighRisk: Bool? = nil,
        challengeId: String? = nil,
        matchedRules: [String]? = nil,
        actualWidth: Double? = nil,
        actualHeight: Double? = nil
    ) {
        self.ok = ok
        self.message = message
        self.blockedHighRisk = blockedHighRisk
        self.challengeId = challengeId
        self.matchedRules = matchedRules
        self.actualWidth = actualWidth
        self.actualHeight = actualHeight
    }
}

public enum CompanionSecurityToken {
    public static func generateHexToken(byteCount: Int = 16) -> String {
        let count = max(8, byteCount)
        var rng = SystemRandomNumberGenerator()
        var bytes = [UInt8](repeating: 0, count: count)
        for i in 0..<count {
            bytes[i] = UInt8.random(in: 0...UInt8.max, using: &rng)
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    public static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count, !a.isEmpty else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count {
            diff |= a[i] ^ b[i]
        }
        return diff == 0
    }
}

// MARK: - v1.0 Remote Gesture Presets, Deep Links & WebSocket Protocol

public enum CompanionGesturePreset: String, Codable, Sendable, CaseIterable {
    case content
    case canvas
    case trackpad
}

public enum CompanionDeepLinkMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case disabled
    case pinOnly
    case oneTimeClaim

    public var id: String { rawValue }
}

public enum CompanionMouseButton: String, Codable, Sendable, Hashable {
    case left
    case right
    case middle
}

public struct CompanionKeyModifiers: Codable, Sendable, Equatable {
    public let cmd: Bool
    public let ctrl: Bool
    public let opt: Bool
    public let shift: Bool

    public init(cmd: Bool = false, ctrl: Bool = false, opt: Bool = false, shift: Bool = false) {
        self.cmd = cmd
        self.ctrl = ctrl
        self.opt = opt
        self.shift = shift
    }
}

/// Issues short-lived single-use claim codes bound to one `pinID` for private mobile deep-links (e.g. Bark).
public struct CompanionOneTimeClaimStore: Sendable {
    private struct Entry: Sendable {
        let code: String
        let pinID: UUID
        let expiresAt: TimeInterval
    }

    public let ttlSeconds: TimeInterval
    private var entries: [Entry] = []

    public init(ttlSeconds: TimeInterval = 300.0) {
        self.ttlSeconds = max(10.0, ttlSeconds)
    }

    public mutating func issue(pinID: UUID, now: TimeInterval) -> String {
        pruneExpired(now: now)
        if entries.count >= 64 {
            entries.removeFirst(entries.count - 63)
        }
        let code = CompanionSecurityToken.generateHexToken(byteCount: 12)
        entries.append(Entry(code: code, pinID: pinID, expiresAt: now + ttlSeconds))
        return code
    }

    public mutating func consume(code: String, expectedPinID: UUID?, now: TimeInterval) -> UUID? {
        pruneExpired(now: now)
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let index = entries.firstIndex(where: {
            CompanionSecurityToken.constantTimeEqual($0.code, trimmed)
        }) else {
            return nil
        }
        let entry = entries[index]
        guard entry.expiresAt >= now else {
            entries.remove(at: index)
            return nil
        }
        if let expectedPinID, entry.pinID != expectedPinID {
            return nil
        }
        entries.remove(at: index)
        return entry.pinID
    }

    private mutating func pruneExpired(now: TimeInterval) {
        entries.removeAll { $0.expiresAt < now }
    }
}

/// Evaluates whether a hardware keyboard shortcut must be blocked in single-app remote fence mode.
public enum CompanionRemoteFencePolicy {
    public static func isBlockedSingleAppShortcut(
        keyCode: UInt16,
        modifiers: CompanionKeyModifiers,
        isFullDesktop: Bool
    ) -> Bool {
        if isFullDesktop {
            return false
        }
        if modifiers.cmd {
            switch keyCode {
            case 48, 49, 4, 12: // Tab, Space, H, Q
                return true
            default:
                break
            }
        }
        if modifiers.ctrl && (123...126).contains(keyCode) {
            // Ctrl + Arrow keys trigger Mission Control / Space switching
            return true
        }
        return false
    }
}

public struct CompanionClaimRequest: Codable, Sendable, Equatable {
    public let claim: String
    public let pinId: String?

    public init(claim: String, pinId: String? = nil) {
        self.claim = claim
        self.pinId = pinId
    }
}

public struct CompanionClaimResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let token: String?
    public let pinId: String?
    public let message: String

    public init(ok: Bool, token: String? = nil, pinId: String? = nil, message: String) {
        self.ok = ok
        self.token = token
        self.pinId = pinId
        self.message = message
    }
}

public struct CompanionWSClientMessage: Codable, Sendable, Equatable {
    public let type: String
    public let pinId: String?
    public let maxWidth: Double?
    public let quality: Double?
    public let nx: Double?
    public let ny: Double?
    public let dx: Double?
    public let dy: Double?
    public let relative: Bool?
    public let button: CompanionMouseButton?
    public let clickCount: Int?
    public let modifiers: CompanionKeyModifiers?
    public let deltaX: Double?
    public let deltaY: Double?
    public let isPinchZoom: Bool?
    public let keyCode: UInt16?
    public let isDown: Bool?
    public let text: String?
    public let submitMode: String?
    public let stageEnabled: Bool?
    public let stageOrientation: String?
    public let viewportWidth: Double?
    public let viewportHeight: Double?
    public let dpr: Double?
}

public struct CompanionWSFrameHeader: Codable, Sendable, Equatable {
    public let pinId: String
    public let width: Int
    public let height: Int
    public let hash: String
    public let seq: UInt64

    public init(pinId: String, width: Int, height: Int, hash: String, seq: UInt64) {
        self.pinId = pinId
        self.width = width
        self.height = height
        self.hash = hash
        self.seq = seq
    }
}

public enum CompanionWSBinaryFrame {
    /// Packs `[4-byte big-endian headerLen][JSON header][raw JPEG bytes]` for zero-Base64 WebSocket frame streaming.
    public static func encode(header: CompanionWSFrameHeader, jpegData: Data) -> Data? {
        guard let headerData = try? JSONEncoder().encode(header) else {
            return nil
        }
        var out = Data(capacity: 4 + headerData.count + jpegData.count)
        var lenBE = UInt32(headerData.count).bigEndian
        withUnsafeBytes(of: &lenBE) { out.append(contentsOf: $0) }
        out.append(headerData)
        out.append(jpegData)
        return out
    }
}

public struct CompanionWSServerMessage: Codable, Sendable, Equatable {
    public let type: String
    public let ok: Bool?
    public let message: String?
    public let pinId: String?
    public let driftedAppName: String?
    public let driftedBundleId: String?
    public let stageActive: Bool?
    public let stageMode: String?
    public let actualWidth: Double?
    public let actualHeight: Double?
    public let stageSupported: Bool?

    public init(
        type: String,
        ok: Bool? = nil,
        message: String? = nil,
        pinId: String? = nil,
        driftedAppName: String? = nil,
        driftedBundleId: String? = nil,
        stageActive: Bool? = nil,
        stageMode: String? = nil,
        actualWidth: Double? = nil,
        actualHeight: Double? = nil,
        stageSupported: Bool? = nil
    ) {
        self.type = type
        self.ok = ok
        self.message = message
        self.pinId = pinId
        self.driftedAppName = driftedAppName
        self.driftedBundleId = driftedBundleId
        self.stageActive = stageActive
        self.stageMode = stageMode
        self.actualWidth = actualWidth
        self.actualHeight = actualHeight
        self.stageSupported = stageSupported
    }
}
