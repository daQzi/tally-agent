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
    public var endpointId: String?
    public var cloudHostId: String?
    public var wolMacAddress: String?

    public var resolvedEndpointId: String {
        let ep = (endpointId ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if Self.isHexEndpointId(ep) { return ep }
        let cleanTarget = target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return Self.isHexEndpointId(cleanTarget) ? cleanTarget : ""
    }

    public var resolvedCloudHostId: String {
        (cloudHostId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func isHexEndpointId(_ raw: String) -> Bool {
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.count == 64 && clean.allSatisfy(\.isHexDigit)
    }

    public static func isCloudRecordId(_ raw: String) -> Bool {
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.hasPrefix("dev_") || clean.hasPrefix("hst_")
    }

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
    var peerHint: String {
        if !remoteDeviceId.isEmpty { return remoteDeviceId }
        if !resolvedEndpointId.isEmpty { return resolvedEndpointId }
        return deviceCode
    }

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
        lastConnectedMs: UInt64 = 0,
        endpointId: String? = nil,
        cloudHostId: String? = nil,
        wolMacAddress: String? = nil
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
        self.endpointId = endpointId
        self.cloudHostId = cloudHostId
        self.wolMacAddress = wolMacAddress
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
        if clean.count == 64 && clean.allSatisfy({ $0.isHexDigit }) {
            return "云端已同步 · 一键免扫码直连"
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
              let raw = try? JSONDecoder().decode([DeviceBookEntry].self, from: data)
        else {
            return []
        }
        let deduped = deduplicateEntries(raw)
        if deduped.count != raw.count || deduped != sortEntries(raw) {
            saveEntriesInternal(deduped)
        }
        return deduped
    }

    public func saveEntries(_ entries: [DeviceBookEntry]) {
        saveEntriesInternal(deduplicateEntries(entries))
    }

    private func saveEntriesInternal(_ entries: [DeviceBookEntry]) {
        let sorted = sortEntries(entries)
        guard let data = try? JSONEncoder().encode(sorted) else { return }
        try? data.write(to: fileURL, options: [.atomic])
    }

    private static let legacyPlaceholderAliases: Set<String> = [
        "dingpin-mac", "dingpin-pc", "tally-mac", "tally-pc", "openuu-mac", "openuu-pc"
    ]

    private func isPlaceholderAlias(_ alias: String) -> Bool {
        let trimmed = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.contains("://") { return true }
        if Self.legacyPlaceholderAliases.contains(trimmed.lowercased()) { return true }
        let noPort = trimmed.split(separator: ":").first.map(String.init) ?? trimmed
        if noPort.range(of: #"^\d{1,3}(\.\d{1,3}){3}$"#, options: .regularExpression) != nil { return true }
        let digits = trimmed.filter(\.isNumber)
        if digits.count == 9 && trimmed.allSatisfy({ $0.isNumber || $0.isWhitespace }) { return true }
        return false
    }

    private func isRawLanIP(_ target: String) -> Bool {
        let clean = target.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.range(of: #"^\d{1,3}(\.\d{1,3}){3}(:\d+)?$"#, options: .regularExpression) != nil
            && !ConnectionMode.isTailscaleAddress(clean)
    }

    private func normalizeEntry(_ entry: DeviceBookEntry) -> DeviceBookEntry {
        var out = entry
        let cleanTarget = entry.target.trimmingCharacters(in: .whitespacesAndNewlines)
        out.target = cleanTarget
        let digits = entry.deviceCode.filter(\.isNumber)
        if digits.count == 9 {
            out.deviceCode = digits
        } else {
            let targetDigits = cleanTarget.filter(\.isNumber)
            if targetDigits.count == 9 && cleanTarget.allSatisfy({ $0.isNumber || $0 == " " || $0 == "-" }) {
                out.deviceCode = targetDigits
            }
        }
        let ep = entry.resolvedEndpointId
        out.endpointId = ep.isEmpty ? nil : ep
        let ch = entry.resolvedCloudHostId.isEmpty
            ? (entry.remoteDeviceId.hasPrefix("hst_") ? entry.remoteDeviceId : "")
            : entry.resolvedCloudHostId
        out.cloudHostId = ch.isEmpty ? nil : ch
        if DeviceBookEntry.isCloudRecordId(entry.remoteDeviceId) {
            out.remoteDeviceId = ""
        }
        return out
    }

    private func entriesMatch(_ lhs: DeviceBookEntry, _ rhs: DeviceBookEntry) -> Bool {
        if !lhs.id.isEmpty && lhs.id == rhs.id { return true }
        let lHost = lhs.resolvedCloudHostId
        let rHost = rhs.resolvedCloudHostId
        if !lHost.isEmpty && lHost == rHost { return true }
        let lEp = lhs.resolvedEndpointId
        let rEp = rhs.resolvedEndpointId
        if !lEp.isEmpty && !rEp.isEmpty && lEp.caseInsensitiveCompare(rEp) == .orderedSame { return true }
        let lCode = lhs.deviceCode.filter(\.isNumber)
        let rCode = rhs.deviceCode.filter(\.isNumber)
        if lCode.count == 9 && rCode.count == 9 && lCode == rCode { return true }
        if !lhs.remoteDeviceId.isEmpty && !rhs.remoteDeviceId.isEmpty && lhs.remoteDeviceId == rhs.remoteDeviceId {
            return true
        }
        let lt = lhs.target.trimmingCharacters(in: .whitespacesAndNewlines)
        let rt = rhs.target.trimmingCharacters(in: .whitespacesAndNewlines)
        return !lt.isEmpty && lt == rt && lhs.port == rhs.port
    }

    private func combineEntries(_ existing: DeviceBookEntry, _ incoming: DeviceBookEntry, preserveDetails: Bool = true) -> DeviceBookEntry {
        let prev = normalizeEntry(existing)
        let next = normalizeEntry(incoming)
        var merged = next
        merged.id = prev.id
        if preserveDetails {
            if !isPlaceholderAlias(prev.alias) {
                merged.alias = prev.alias
            } else if !isPlaceholderAlias(next.alias) {
                merged.alias = next.alias
            } else {
                merged.alias = prev.alias.isEmpty ? next.alias : prev.alias
            }
            if merged.savedPin.isEmpty { merged.savedPin = prev.savedPin }
            merged.favorite = prev.favorite || next.favorite
            if merged.notes.isEmpty { merged.notes = prev.notes }
        }
        if merged.remoteDeviceId.isEmpty { merged.remoteDeviceId = prev.remoteDeviceId }
        if merged.deviceCode.isEmpty { merged.deviceCode = prev.deviceCode }
        if merged.resolvedEndpointId.isEmpty && !prev.resolvedEndpointId.isEmpty {
            merged.endpointId = prev.resolvedEndpointId
        }
        if merged.resolvedCloudHostId.isEmpty && !prev.resolvedCloudHostId.isEmpty {
            merged.cloudHostId = prev.resolvedCloudHostId
        }
        if (merged.wolMacAddress ?? "").isEmpty && !(prev.wolMacAddress ?? "").isEmpty {
            merged.wolMacAddress = prev.wolMacAddress
        }
        if merged.tailscaleAddress.isEmpty { merged.tailscaleAddress = prev.tailscaleAddress }
        if (merged.lanAddress ?? "").isEmpty { merged.lanAddress = prev.lanAddress }
        if (merged.certFingerprint ?? "").isEmpty { merged.certFingerprint = prev.certFingerprint }
        if isRawLanIP(merged.target) && !prev.target.isEmpty && !isRawLanIP(prev.target) {
            merged.target = prev.target
        }
        merged.dingPinAvailable = prev.dingPinAvailable || next.dingPinAvailable
        merged.lastConnectedMs = max(prev.lastConnectedMs, next.lastConnectedMs)
        return merged
    }

    public func deduplicateEntries(_ entries: [DeviceBookEntry]) -> [DeviceBookEntry] {
        var acc: [DeviceBookEntry] = []
        for raw in entries {
            let cleaned = normalizeEntry(raw)
            if let idx = acc.firstIndex(where: { entriesMatch($0, cleaned) }) {
                acc[idx] = combineEntries(acc[idx], cleaned)
            } else {
                acc.append(cleaned)
            }
        }
        return sortEntries(acc)
    }

    public func upsert(_ entry: DeviceBookEntry, preserveDetails: Bool = true) -> [DeviceBookEntry] {
        var list = loadEntries()
        let normalized = normalizeEntry(entry)
        if let idx = list.firstIndex(where: { entriesMatch($0, normalized) }) {
            list[idx] = combineEntries(list[idx], normalized, preserveDetails: preserveDetails)
        } else {
            list.append(normalized)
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

    public func mergeCloudDevices(_ cloudDevices: [MobileCloudDeviceItem]) -> [DeviceBookEntry] {
        mergeCloudDevicesReconciled(cloudDevices, reconcileRemovals: false).entries
    }

    public func mergeCloudDevicesReconciled(
        _ cloudDevices: [MobileCloudDeviceItem],
        reconcileRemovals: Bool
    ) -> (entries: [DeviceBookEntry], removedPeerIDs: [String]) {
        var list = loadEntries()
        var matchedIDs: Set<String> = []
        for dev in cloudDevices where dev.deviceRole.lowercased() == "host" {
            let cleanCode = dev.deviceCode.filter(\.isNumber)
            let validCode = cleanCode.count == 9 ? cleanCode : ""
            let cleanEp = dev.endpointID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let validEp = DeviceBookEntry.isHexEndpointId(cleanEp) ? cleanEp : ""
            let cleanHostID = dev.hostID.trimmingCharacters(in: .whitespacesAndNewlines)

            let primaryTarget: String
            if !validCode.isEmpty {
                primaryTarget = validCode
            } else if !validEp.isEmpty {
                primaryTarget = validEp
            } else if !dev.tailscaleIP.isEmpty {
                primaryTarget = dev.tailscaleIP
            } else {
                primaryTarget = dev.lanHint
            }
            guard !primaryTarget.isEmpty else { continue }

            if let idx = list.firstIndex(where: {
                (!cleanHostID.isEmpty && $0.resolvedCloudHostId == cleanHostID) ||
                (!validEp.isEmpty && ($0.resolvedEndpointId.caseInsensitiveCompare(validEp) == .orderedSame ||
                    $0.target.caseInsensitiveCompare(validEp) == .orderedSame)) ||
                (!validCode.isEmpty && $0.deviceCode == validCode) ||
                (!dev.deviceID.isEmpty && $0.remoteDeviceId == dev.deviceID)
            }) {
                var existing = list[idx]
                if !cleanHostID.isEmpty { existing.cloudHostId = cleanHostID }
                if !validEp.isEmpty { existing.endpointId = validEp }
                if DeviceBookEntry.isCloudRecordId(existing.remoteDeviceId) {
                    existing.remoteDeviceId = ""
                }
                if !validCode.isEmpty && existing.deviceCode != validCode {
                    let targetWasCodeOrLanOrBlank = existing.target.isEmpty ||
                        isRawLanIP(existing.target) ||
                        existing.target.filter(\.isNumber).count == 9 ||
                        DeviceBookEntry.isHexEndpointId(existing.target)
                    existing.deviceCode = validCode
                    if targetWasCodeOrLanOrBlank {
                        existing.target = validCode
                        existing.dingPinAvailable = true
                    }
                }
                if (isRawLanIP(existing.target) || existing.target.isEmpty) && (!validCode.isEmpty || !validEp.isEmpty) {
                    existing.target = primaryTarget
                    existing.dingPinAvailable = true
                }
                if isPlaceholderAlias(existing.alias) && !dev.deviceName.isEmpty && !isPlaceholderAlias(dev.deviceName) {
                    existing.alias = dev.deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if !dev.tailscaleIP.isEmpty {
                    existing.tailscaleAddress = dev.tailscaleIP
                }
                if !dev.lanHint.isEmpty {
                    existing.lanAddress = dev.lanHint
                }
                list[idx] = existing
                matchedIDs.insert(existing.id)
            } else {
                var entry = DeviceBookEntry(
                    alias: dev.deviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? primaryTarget : dev.deviceName.trimmingCharacters(in: .whitespacesAndNewlines),
                    target: primaryTarget,
                    port: DingPinLinkConstants.defaultPort,
                    savedPin: "",
                    favorite: false,
                    notes: "",
                    remoteDeviceId: "",
                    deviceCode: validCode,
                    lastConnectedMs: UInt64(max(0, dev.lastSeenMs)),
                    endpointId: validEp.isEmpty ? nil : validEp,
                    cloudHostId: cleanHostID.isEmpty ? nil : cleanHostID
                )
                entry.tailscaleAddress = dev.tailscaleIP
                entry.lanAddress = dev.lanHint.isEmpty ? nil : dev.lanHint
                entry.dingPinAvailable = !ConnectionMode.isTailscaleAddress(primaryTarget)
                entry.connectionMode = entry.dingPinAvailable ? .dingpin : .tailscale
                list.append(entry)
                matchedIDs.insert(entry.id)
            }
        }

        var removedPeerIDs: [String] = []
        if reconcileRemovals {
            var kept: [DeviceBookEntry] = []
            for item in list {
                if matchedIDs.contains(item.id) {
                    kept.append(item)
                } else if !item.remoteDeviceId.isEmpty && !DeviceBookEntry.isCloudRecordId(item.remoteDeviceId) {
                    removedPeerIDs.append(item.remoteDeviceId)
                }
            }
            list = kept
        }

        let finalEntries = deduplicateEntries(list)
        saveEntriesInternal(finalEntries)
        return (finalEntries, removedPeerIDs)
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
                return false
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
