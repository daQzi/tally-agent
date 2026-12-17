import Foundation

public struct DeviceBookEntry: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var alias: String
    public var target: String
    public var port: Int
    public var savedPin: String
    public var favorite: Bool
    public var notes: String
    public var remoteDeviceId: String
    public var deviceCode: String
    public var lastConnectedMs: UInt64
    private var savedConnectionMode: ConnectionMode?
    private var savedDingPinAvailability: Bool?
    private var savedTailscaleAddress: String?
    var lanAddress: String?
    var certFingerprint: String?

    public var connectionMode: ConnectionMode {
        get { savedConnectionMode ?? (ConnectionMode.isTailscaleAddress(target) ? .tailscale : .dingpin) }
        set { savedConnectionMode = newValue }
    }

    public var dingPinAvailable: Bool {
        get { savedDingPinAvailability ?? !ConnectionMode.isTailscaleAddress(target) }
        set { savedDingPinAvailability = newValue }
    }

    public var tailscaleAddress: String {
        get { savedTailscaleAddress ?? (ConnectionMode.isTailscaleAddress(target) ? target : "") }
        set { savedTailscaleAddress = newValue }
    }

    public var connectionTarget: String { connectionMode == .tailscale ? tailscaleAddress : target }
    var peerHint: String { remoteDeviceId.isEmpty ? deviceCode : remoteDeviceId }

    var connectionOptions: ConnectionOptions {
        ConnectionOptions(mode: connectionMode, peer_hint: peerHint, device_code: deviceCode,
                          lan_address: lanAddress ?? "", cert_fingerprint: certFingerprint ?? "")
    }

    public init(
        id: String = UUID().uuidString,
        alias: String,
        target: String,
        port: Int = DingPinLinkConstants.defaultPort,
        savedPin: String = "",
        favorite: Bool = false,
        notes: String = "",
        remoteDeviceId: String = "",
        deviceCode: String = "",
        lastConnectedMs: UInt64 = 0
    ) {
        self.id = id
        self.alias = alias
        self.target = target
        self.port = port
        self.savedPin = savedPin
        self.favorite = favorite
        self.notes = notes
        self.remoteDeviceId = remoteDeviceId
        self.deviceCode = deviceCode
        self.lastConnectedMs = lastConnectedMs
    }

    @MainActor
    public var displayAlias: String {
        if alias.isEmpty || alias.contains("://") { return L10nStore.shared.t("pair.computer") }
        return alias.replacingOccurrences(of: "openuu", with: "Tally", options: .caseInsensitive)
    }

    @MainActor
    public var displayTarget: String {
        let clean = connectionTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = clean.filter(\.isNumber)
        if digits.count == 9 && clean.allSatisfy({ $0.isNumber || $0 == " " || $0 == "-" }) {
            let s = Array(digits)
            return "\(String(s[0..<3])) \(String(s[3..<6])) \(String(s[6..<9]))"
        }
        if clean.hasPrefix("tally://") || clean.hasPrefix("openuu://") || clean.hasPrefix("dingpin://") {
            if deviceCode.count == 9 {
                let s = Array(deviceCode)
                let formatted = "\(String(s[0..<3])) \(String(s[3..<6])) \(String(s[6..<9]))"
                return L10nStore.shared.f("device.ticket_with_code", formatted)
            }
            return L10nStore.shared.t("device.ticket_only")
        }
        if port == DingPinLinkConstants.defaultPort || clean.contains(":") {
            return clean
        }
        return "\(clean):\(port)"
    }
}

@MainActor
public final class DeviceBookStore {
    private let fileURL: URL

    private static let autoReconnectKey = "dingpin.auto_reconnect_last_host"
    private static let lastDeviceIDKey = "dingpin.last_device_id"
    private static let lastTargetKey = "dingpin.last_target"
    private static let lastPinKey = "dingpin.last_pin"
    private static let lastPortKey = "dingpin.last_port"
    private static let appearanceKey = "dingpin.appearance_mode"

    public init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("DingPin", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("device_book.json", isDirectory: false)
    }

    public func loadEntries() -> [DeviceBookEntry] {
        guard let data = try? Data(contentsOf: fileURL),
              let entries = try? JSONDecoder().decode([DeviceBookEntry].self, from: data)
        else {
            return []
        }
        return sortEntries(entries)
    }

    public func saveEntries(_ entries: [DeviceBookEntry]) {
        let sorted = sortEntries(entries)
        guard let data = try? JSONEncoder().encode(sorted) else { return }
        try? data.write(to: fileURL, options: [.atomic])
    }

    public func upsert(_ entry: DeviceBookEntry, preserveDetails: Bool = true) -> [DeviceBookEntry] {
        var list = loadEntries()
        let cleanTarget = entry.target.trimmingCharacters(in: .whitespacesAndNewlines)
        if let idx = list.firstIndex(where: {
            if $0.id == entry.id || (!entry.remoteDeviceId.isEmpty && $0.remoteDeviceId == entry.remoteDeviceId) {
                return true
            }
            guard entry.remoteDeviceId.isEmpty || $0.remoteDeviceId.isEmpty else { return false }
            return (!entry.deviceCode.isEmpty && $0.deviceCode == entry.deviceCode) ||
                (!cleanTarget.isEmpty && $0.target == cleanTarget && $0.port == entry.port)
        }) {
            let previous = list[idx]
            var merged = entry
            merged.id = previous.id
            if preserveDetails {
                let alias = previous.alias
                if !alias.isEmpty && !alias.contains("://") && alias != previous.target {
                    merged.alias = alias
                }
                if merged.savedPin.isEmpty { merged.savedPin = previous.savedPin }
                if merged.remoteDeviceId.isEmpty { merged.remoteDeviceId = previous.remoteDeviceId }
                if merged.deviceCode.isEmpty { merged.deviceCode = previous.deviceCode }
                merged.favorite = previous.favorite
                merged.notes = previous.notes
            }
            list[idx] = merged
        } else {
            list.append(entry)
        }
        saveEntries(list)
        return loadEntries()
    }

    public func remove(id: String) -> [DeviceBookEntry] {
        var list = loadEntries()
        list.removeAll { $0.id == id }
        saveEntries(list)
        return list
    }

    private func sortEntries(_ entries: [DeviceBookEntry]) -> [DeviceBookEntry] {
        entries.sorted { lhs, rhs in
            if lhs.favorite != rhs.favorite { return lhs.favorite && !rhs.favorite }
            return lhs.lastConnectedMs > rhs.lastConnectedMs
        }
    }

    public var autoReconnectLastHost: Bool {
        get {
            if UserDefaults.standard.object(forKey: Self.autoReconnectKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: Self.autoReconnectKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.autoReconnectKey)
        }
    }

    public var lastDeviceID: String {
        get { UserDefaults.standard.string(forKey: Self.lastDeviceIDKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: Self.lastDeviceIDKey) }
    }

    public var lastTarget: String {
        get { UserDefaults.standard.string(forKey: Self.lastTargetKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: Self.lastTargetKey) }
    }

    public var lastPin: String {
        get { UserDefaults.standard.string(forKey: Self.lastPinKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: Self.lastPinKey) }
    }

    public var lastPort: Int {
        get {
            let p = UserDefaults.standard.integer(forKey: Self.lastPortKey)
            return p > 0 ? p : DingPinLinkConstants.defaultPort
        }
        set { UserDefaults.standard.set(newValue, forKey: Self.lastPortKey) }
    }

    public var appearanceMode: AppAppearanceMode {
        get {
            let raw = UserDefaults.standard.string(forKey: Self.appearanceKey) ?? ""
            return AppAppearanceMode(rawValue: raw) ?? .system
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.appearanceKey)
        }
    }
}
