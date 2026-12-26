import CryptoKit
import Foundation
import Observation
import Security
import UIKit

public struct MobileCloudConfig: Codable, Sendable, Equatable {
    public let cloudURL: String
    public let entitlementPubkeyB64: String

    public init(cloudURL: String = "", entitlementPubkeyB64: String = "") {
        self.cloudURL = cloudURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.entitlementPubkeyB64 = entitlementPubkeyB64.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var isEnabled: Bool { !cloudURL.isEmpty }

    enum CodingKeys: String, CodingKey {
        case cloudURL = "cloud_url"
        case entitlementPubkeyB64 = "cloud_entitlement_pubkey"
    }
}

public enum MobileMembershipPlan: String, Codable, Sendable, Equatable {
    case free
    case pro

    public var badgeLabel: String { rawValue.uppercased() }
}

public enum MobileRelayProfileKind: String, Codable, Sendable, Equatable {
    case economy
    case pro
}

public struct MobileCloudUserProfile: Codable, Sendable, Equatable {
    public let id: String
    public let displayName: String
    public let identifier: String
    public let email: String
    public let phone: String

    public init(id: String, displayName: String, identifier: String, email: String = "", phone: String = "") {
        self.id = id
        self.displayName = displayName
        self.identifier = identifier
        self.email = email
        self.phone = phone
    }

    enum CodingKeys: String, CodingKey {
        case id
        case displayName = "display_name"
        case identifier
        case email
        case phone
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? ""
        identifier = try c.decodeIfPresent(String.self, forKey: .identifier) ?? ""
        email = try c.decodeIfPresent(String.self, forKey: .email) ?? ""
        phone = try c.decodeIfPresent(String.self, forKey: .phone) ?? ""
    }
}

public struct MobileEntitlementFeatures: Codable, Sendable, Equatable {
    public let managedAI: Bool
    public let managedSTT: Bool
    public let proRelay: Bool
    public let accountDeviceSync: Bool
    public let cloudBlindPush: Bool
    public let mobileTeleprompter: Bool
    public let highFPS: Bool
    public let highFPSLimitedFree: Bool

    public init(
        managedAI: Bool = true,
        managedSTT: Bool = true,
        proRelay: Bool = false,
        accountDeviceSync: Bool = true,
        cloudBlindPush: Bool = true,
        mobileTeleprompter: Bool = true,
        highFPS: Bool = true,
        highFPSLimitedFree: Bool = false
    ) {
        self.managedAI = managedAI
        self.managedSTT = managedSTT
        self.proRelay = proRelay
        self.accountDeviceSync = accountDeviceSync
        self.cloudBlindPush = cloudBlindPush
        self.mobileTeleprompter = mobileTeleprompter
        self.highFPS = highFPS
        self.highFPSLimitedFree = highFPSLimitedFree
    }
}

public struct MobileEntitlementLimits: Codable, Sendable, Equatable {
    public let maxSyncedHosts: Int
    public let maxSyncedMobiles: Int
    public let relayProfile: MobileRelayProfileKind
    public let relayMaxBitrateBps: Int
    public let relayMaxFPS: Int
    public let relayMaxLongEdge: Int
    public let dailyRemoteCommands: Int
    public let dailyPushLimit: Int
    public let teleprompterFreeMinutes: Int

    public init(
        maxSyncedHosts: Int = 1,
        maxSyncedMobiles: Int = 1,
        relayProfile: MobileRelayProfileKind = .economy,
        relayMaxBitrateBps: Int = 1_500_000,
        relayMaxFPS: Int = 20,
        relayMaxLongEdge: Int = 1600,
        dailyRemoteCommands: Int = 20,
        dailyPushLimit: Int = 30,
        teleprompterFreeMinutes: Int = 5
    ) {
        self.maxSyncedHosts = maxSyncedHosts
        self.maxSyncedMobiles = maxSyncedMobiles
        self.relayProfile = relayProfile
        self.relayMaxBitrateBps = relayMaxBitrateBps
        self.relayMaxFPS = relayMaxFPS
        self.relayMaxLongEdge = relayMaxLongEdge
        self.dailyRemoteCommands = dailyRemoteCommands
        self.dailyPushLimit = dailyPushLimit
        self.teleprompterFreeMinutes = teleprompterFreeMinutes
    }
}

public struct MobileEntitlementUsage: Codable, Sendable, Equatable {
    public let aiCreditsUsed: Int
    public let aiCreditsTotal: Int
    public let sttMinutesUsed: Int
    public let sttMinutesTotal: Int
    public let remoteCommandsToday: Int
    public let syncedDevicesCount: Int

    public init(
        aiCreditsUsed: Int = 0,
        aiCreditsTotal: Int = 30,
        sttMinutesUsed: Int = 0,
        sttMinutesTotal: Int = 30,
        remoteCommandsToday: Int = 0,
        syncedDevicesCount: Int = 1
    ) {
        self.aiCreditsUsed = aiCreditsUsed
        self.aiCreditsTotal = aiCreditsTotal
        self.sttMinutesUsed = sttMinutesUsed
        self.sttMinutesTotal = sttMinutesTotal
        self.remoteCommandsToday = remoteCommandsToday
        self.syncedDevicesCount = syncedDevicesCount
    }
}

public struct MobileEntitlementPayload: Codable, Sendable, Equatable {
    public let schemaVersion: Int
    public let userID: String
    public let plan: MobileMembershipPlan
    public let planStatus: String
    public let periodEndMs: Int64
    public let issuedAtMs: Int64
    public let expiresAtMs: Int64
    public let graceUntilMs: Int64
    public let features: MobileEntitlementFeatures
    public let limits: MobileEntitlementLimits
    public let usage: MobileEntitlementUsage

    public static func freeFallback(userID: String = "") -> MobileEntitlementPayload {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        return MobileEntitlementPayload(
            schemaVersion: 1,
            userID: userID,
            plan: .free,
            planStatus: "active",
            periodEndMs: 0,
            issuedAtMs: nowMs,
            expiresAtMs: nowMs + 86_400_000,
            graceUntilMs: nowMs + 3 * 86_400_000,
            features: MobileEntitlementFeatures(),
            limits: MobileEntitlementLimits(),
            usage: MobileEntitlementUsage()
        )
    }
}

public struct MobileRelayTokenResponse: Codable, Sendable, Equatable {
    public let coordURL: String
    public let relayURL: String
    public let relayURLs: [String]
    public let relayAuthToken: String
    public let relayProfile: MobileRelayProfileKind
    public let pushQuotaToken: String
    public let expiresAtMs: Int64
    public let udpRelayEnabled: Bool
    public let udpRelayPort: Int

    public init(
        coordURL: String,
        relayURL: String,
        relayURLs: [String] = [],
        relayAuthToken: String,
        relayProfile: MobileRelayProfileKind = .economy,
        pushQuotaToken: String = "",
        expiresAtMs: Int64 = 0,
        udpRelayEnabled: Bool = true,
        udpRelayPort: Int = 7842
    ) {
        self.coordURL = coordURL
        self.relayURL = relayURL
        self.relayURLs = relayURLs
        self.relayAuthToken = relayAuthToken
        self.relayProfile = relayProfile
        self.pushQuotaToken = pushQuotaToken
        self.expiresAtMs = expiresAtMs
        self.udpRelayEnabled = udpRelayEnabled
        self.udpRelayPort = udpRelayPort
    }

    enum CodingKeys: String, CodingKey {
        case coordURL, relayURL, relayURLs, relayAuthToken, relayProfile, pushQuotaToken, expiresAtMs
        case udpRelayEnabled, udpRelayPort
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        coordURL = try c.decodeIfPresent(String.self, forKey: .coordURL) ?? ""
        relayURL = try c.decodeIfPresent(String.self, forKey: .relayURL) ?? ""
        relayURLs = try c.decodeIfPresent([String].self, forKey: .relayURLs) ?? []
        relayAuthToken = try c.decodeIfPresent(String.self, forKey: .relayAuthToken) ?? ""
        relayProfile = try c.decodeIfPresent(MobileRelayProfileKind.self, forKey: .relayProfile) ?? .economy
        pushQuotaToken = try c.decodeIfPresent(String.self, forKey: .pushQuotaToken) ?? ""
        expiresAtMs = try c.decodeIfPresent(Int64.self, forKey: .expiresAtMs) ?? 0
        udpRelayEnabled = try c.decodeIfPresent(Bool.self, forKey: .udpRelayEnabled) ?? true
        udpRelayPort = try c.decodeIfPresent(Int.self, forKey: .udpRelayPort) ?? (udpRelayEnabled ? 7842 : 0)
    }
}

public struct MobileCloudOfferItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String { offerID }
    public let offerID: String
    public let planID: String
    public let title: String
    public let subtitle: String
    public let badge: String
    public let recommended: Bool
    public let currency: String
    public let amountMinor: Int
    public let originalAmountMinor: Int?
    public let durationDays: Int
    public let channel: String
    public let paymentMethods: [String]
    public let purchasable: Bool

    enum CodingKeys: String, CodingKey {
        case offerID = "offer_id"
        case planID = "plan_id"
        case title, subtitle, badge, recommended, currency, channel, purchasable
        case amountMinor = "amount_minor"
        case originalAmountMinor = "original_amount_minor"
        case durationDays = "duration_days"
        case paymentMethods = "payment_methods"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        offerID = try c.decodeIfPresent(String.self, forKey: .offerID) ?? ""
        planID = try c.decodeIfPresent(String.self, forKey: .planID) ?? "pro"
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        badge = try c.decodeIfPresent(String.self, forKey: .badge) ?? ""
        recommended = try c.decodeIfPresent(Bool.self, forKey: .recommended) ?? false
        currency = try c.decodeIfPresent(String.self, forKey: .currency) ?? "CNY"
        amountMinor = try c.decodeIfPresent(Int.self, forKey: .amountMinor) ?? 0
        originalAmountMinor = try c.decodeIfPresent(Int.self, forKey: .originalAmountMinor)
        durationDays = try c.decodeIfPresent(Int.self, forKey: .durationDays) ?? 30
        channel = try c.decodeIfPresent(String.self, forKey: .channel) ?? ""
        paymentMethods = try c.decodeIfPresent([String].self, forKey: .paymentMethods) ?? []
        purchasable = try c.decodeIfPresent(Bool.self, forKey: .purchasable) ?? true
    }

    public var isEpay: Bool { channel.lowercased() == "epay" && amountMinor > 0 && purchasable }

    public var displayPriceYuan: String {
        let yuan = amountMinor / 100
        let fen = amountMinor % 100
        return fen == 0 ? "¥\(yuan)" : String(format: "¥%d.%02d", yuan, fen)
    }

    public var displayOriginalYuan: String? {
        guard let orig = originalAmountMinor, orig > amountMinor else { return nil }
        let yuan = orig / 100
        let fen = orig % 100
        return fen == 0 ? "¥\(yuan)" : String(format: "¥%d.%02d", yuan, fen)
    }
}

public struct MobileCloudOrderResponse: Codable, Sendable, Equatable {
    public let orderID: String
    public let offerID: String
    public let planID: String
    public let channel: String
    public let paymentMethod: String
    public let currency: String
    public let amountMinor: Int
    public let durationDays: Int
    public let status: String
    public let checkoutURL: String
    public let qrCodeURL: String?

    enum CodingKeys: String, CodingKey {
        case orderID = "order_id"
        case offerID = "offer_id"
        case planID = "plan_id"
        case channel, currency, status
        case paymentMethod = "payment_method"
        case amountMinor = "amount_minor"
        case durationDays = "duration_days"
        case checkoutURL = "checkout_url"
        case qrCodeURL = "qr_code_url"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        orderID = try c.decodeIfPresent(String.self, forKey: .orderID) ?? ""
        offerID = try c.decodeIfPresent(String.self, forKey: .offerID) ?? ""
        planID = try c.decodeIfPresent(String.self, forKey: .planID) ?? "pro"
        channel = try c.decodeIfPresent(String.self, forKey: .channel) ?? ""
        paymentMethod = try c.decodeIfPresent(String.self, forKey: .paymentMethod) ?? ""
        currency = try c.decodeIfPresent(String.self, forKey: .currency) ?? "CNY"
        amountMinor = try c.decodeIfPresent(Int.self, forKey: .amountMinor) ?? 0
        durationDays = try c.decodeIfPresent(Int.self, forKey: .durationDays) ?? 30
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "pending_payment"
        checkoutURL = try c.decodeIfPresent(String.self, forKey: .checkoutURL) ?? ""
        qrCodeURL = try c.decodeIfPresent(String.self, forKey: .qrCodeURL)
    }
}

public struct MobileCloudDeviceItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String { deviceID.isEmpty ? hostID : deviceID }
    public let deviceID: String
    public let hostID: String
    public let endpointID: String
    public let deviceCode: String
    public let deviceName: String
    public let platform: String
    public let deviceRole: String
    public let lanHint: String
    public let tailscaleIP: String
    public let online: Bool
    public let quotaState: String
    public let lastSeenMs: Int64

    public var isFrozenOverQuota: Bool {
        quotaState.lowercased() == "frozen_over_quota"
    }

    public init(
        deviceID: String,
        hostID: String = "",
        endpointID: String = "",
        deviceCode: String = "",
        deviceName: String,
        platform: String,
        deviceRole: String,
        lanHint: String = "",
        tailscaleIP: String = "",
        online: Bool = false,
        quotaState: String = "active",
        lastSeenMs: Int64 = 0
    ) {
        self.deviceID = deviceID
        self.hostID = hostID
        self.endpointID = endpointID
        self.deviceCode = deviceCode
        self.deviceName = deviceName
        self.platform = platform
        self.deviceRole = deviceRole
        self.lanHint = lanHint
        self.tailscaleIP = tailscaleIP
        self.online = online
        self.quotaState = quotaState
        self.lastSeenMs = lastSeenMs
    }
}

public struct MobileAgentHookSession: Codable, Sendable, Equatable, Identifiable {
    public var id: String { sessionID }
    public let sessionID: String
    public let agent: String
    public let agentName: String
    public let projectName: String
    public let sessionTitle: String
    public let cwd: String
    public let phase: String
    public let headline: String
    public let detail: String
    public let markdownBody: String
    public let updatedAtMs: Int64
    public let matchedWindowID: UInt32?
    public let matchedBundleID: String

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case agent
        case agentName = "agent_name"
        case projectName = "project_name"
        case sessionTitle = "session_title"
        case cwd
        case phase
        case headline
        case detail
        case markdownBody = "markdown_body"
        case updatedAtMs = "updated_at_ms"
        case matchedWindowID = "matched_window_id"
        case matchedBundleID = "matched_bundle_id"
    }

    public init(
        sessionID: String = UUID().uuidString,
        agent: String = "agent",
        agentName: String = "",
        projectName: String = "",
        sessionTitle: String = "",
        cwd: String = "",
        phase: String = "running",
        headline: String = "",
        detail: String = "",
        markdownBody: String = "",
        updatedAtMs: Int64 = 0,
        matchedWindowID: UInt32? = nil,
        matchedBundleID: String = ""
    ) {
        self.sessionID = sessionID
        self.agent = agent
        self.agentName = agentName.isEmpty ? agent : agentName
        self.projectName = projectName
        self.sessionTitle = sessionTitle
        self.cwd = cwd
        self.phase = phase
        self.headline = headline
        self.detail = detail
        self.markdownBody = markdownBody
        self.updatedAtMs = updatedAtMs
        self.matchedWindowID = matchedWindowID
        self.matchedBundleID = matchedBundleID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try c.decodeIfPresent(String.self, forKey: .sessionID) ?? UUID().uuidString
        agent = try c.decodeIfPresent(String.self, forKey: .agent) ?? "agent"
        agentName = try c.decodeIfPresent(String.self, forKey: .agentName) ?? agent
        projectName = try c.decodeIfPresent(String.self, forKey: .projectName) ?? ""
        sessionTitle = try c.decodeIfPresent(String.self, forKey: .sessionTitle) ?? ""
        cwd = try c.decodeIfPresent(String.self, forKey: .cwd) ?? ""
        phase = try c.decodeIfPresent(String.self, forKey: .phase) ?? "running"
        headline = try c.decodeIfPresent(String.self, forKey: .headline) ?? ""
        detail = try c.decodeIfPresent(String.self, forKey: .detail) ?? ""
        markdownBody = try c.decodeIfPresent(String.self, forKey: .markdownBody) ?? ""
        updatedAtMs = try c.decodeIfPresent(Int64.self, forKey: .updatedAtMs) ?? 0
        matchedWindowID = try c.decodeIfPresent(UInt32.self, forKey: .matchedWindowID)
        matchedBundleID = try c.decodeIfPresent(String.self, forKey: .matchedBundleID) ?? ""
    }

    public var fullReplyMarkdown: String {
        let trimmed = markdownBody.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? detail.trimmingCharacters(in: .whitespacesAndNewlines) : trimmed
    }

    public var needsAttention: Bool {
        ["needs_attention", "failed", "waiting_approval", "waiting_input", "error", "blocked"].contains(phase.lowercased())
    }

    public var isWorking: Bool {
        ["working", "running", "busy"].contains(phase.lowercased())
    }
}

public struct MobileLiveQATeleprompterEvent: Codable, Sendable, Equatable {
    public let mode: String
    public let active: Bool
    public let question: String
    public let answerMarkdown: String
    public let isStreaming: Bool
    public let citedSources: [String]
    public let elapsedSeconds: Int
    public let updatedAtMs: Int64

    enum CodingKeys: String, CodingKey {
        case mode
        case active
        case question
        case answerMarkdown = "answer_markdown"
        case isStreaming = "is_streaming"
        case citedSources = "cited_sources"
        case elapsedSeconds = "elapsed_seconds"
        case updatedAtMs = "updated_at_ms"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.decodeIfPresent(String.self, forKey: .mode) ?? "live_qa"
        active = try c.decodeIfPresent(Bool.self, forKey: .active) ?? false
        question = try c.decodeIfPresent(String.self, forKey: .question) ?? ""
        answerMarkdown = try c.decodeIfPresent(String.self, forKey: .answerMarkdown) ?? ""
        isStreaming = try c.decodeIfPresent(Bool.self, forKey: .isStreaming) ?? false
        citedSources = try c.decodeIfPresent([String].self, forKey: .citedSources) ?? []
        elapsedSeconds = try c.decodeIfPresent(Int.self, forKey: .elapsedSeconds) ?? 0
        updatedAtMs = try c.decodeIfPresent(Int64.self, forKey: .updatedAtMs) ?? 0
    }
}

public struct MobileBoundHostQuotaConflictItem: Sendable, Equatable, Identifiable {
    public var id: String { hostID }
    public let hostID: String
    public let displayName: String
    public let platform: String
    public let deviceCode: String
    public let online: Bool

    public init(hostID: String, displayName: String, platform: String, deviceCode: String = "", online: Bool = false) {
        self.hostID = hostID
        self.displayName = displayName
        self.platform = platform
        self.deviceCode = deviceCode
        self.online = online
    }
}

public struct MobileBindHostQuotaConflict: Sendable, Equatable {
    public let maxBoundHosts: Int
    public let activeCount: Int
    public let planID: String
    public let activeHosts: [MobileBoundHostQuotaConflictItem]

    public init(maxBoundHosts: Int, activeCount: Int, planID: String, activeHosts: [MobileBoundHostQuotaConflictItem]) {
        self.maxBoundHosts = maxBoundHosts
        self.activeCount = activeCount
        self.planID = planID
        self.activeHosts = activeHosts
    }
}

public enum MobileBindHostResult: Sendable, Equatable {
    case bound
    case quotaExceeded(MobileBindHostQuotaConflict)
    case failed(String)
}

private struct MobileCloudErrorBody: Decodable {
    let error: String?
    let code: String?
    let message: String?
    let detail: String?
}

private enum CloudKeychainStore {
    private static let service = "app.tally.ios.cloud"

    static func save(_ value: String, account: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func load(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// Native iOS client for Tally Cloud authentication and entitlements via pinned Rust TLS.
@MainActor
@Observable
public final class CloudAccountStore {
    public private(set) var config: MobileCloudConfig
    public private(set) var user: MobileCloudUserProfile?
    public private(set) var entitlement: MobileEntitlementPayload = .freeFallback()
    public private(set) var relayToken: MobileRelayTokenResponse?
    public private(set) var syncedDevices: [MobileCloudDeviceItem] = []
    public private(set) var offers: [MobileCloudOfferItem] = []
    public private(set) var activeCheckoutOrder: MobileCloudOrderResponse?
    public private(set) var maxBoundHosts: Int = 1
    public private(set) var activeHostCount: Int = 0
    public private(set) var planExpiresAtText: String = ""
    public private(set) var trialAvailable: Bool = false
    public private(set) var isBusy = false
    public private(set) var errorMessage: String?
    public private(set) var statusBanner: String?

    public var isCloudEnabled: Bool { config.isEnabled }
    public var isLoggedIn: Bool { user != nil && !(accessToken?.isEmpty ?? true) }
    public var isPro: Bool { entitlement.plan == .pro && entitlement.planStatus != "expired" }
    public var requiresLoginGate: Bool { isCloudEnabled && !isLoggedIn }
    public var effectiveMaxBoundHosts: Int { max(maxBoundHosts, entitlement.limits.maxSyncedHosts, 1) }
    public var epayOffers: [MobileCloudOfferItem] { offers.filter(\.isEpay) }

    @ObservationIgnored public var onDevicesSynced: (([MobileCloudDeviceItem]) -> Void)?
    @ObservationIgnored public var onRelayTokenUpdated: ((MobileRelayTokenResponse?) -> Void)?
    @ObservationIgnored public var onNetworkConfigUpdated: ((_ coordURL: String, _ directDomains: [String]) -> Void)?
    @ObservationIgnored public var onSessionCleared: (() -> Void)?
    @ObservationIgnored public private(set) var latestNetworkConfig: (coordURL: String, directDomains: [String])?
    @ObservationIgnored public var deviceIdentityProvider: (() -> (deviceID: String, endpointID: String))?

    @ObservationIgnored private var accessToken: String?
    @ObservationIgnored private var activeSessionID: String = ""
    @ObservationIgnored private var activeRelayTicket: String = ""
    @ObservationIgnored private var relayLeaseTask: Task<Void, Never>?

    private static let installationIDKey = "tally.ios.cloud.installation_id"
    private static let cachedEntitlementKey = "tally.ios.cloud.entitlement_v2"

    public init() {
        let envURL = ProcessInfo.processInfo.environment["TALLY_CLOUD_URL"] ?? ""
        let envPubkey = ProcessInfo.processInfo.environment["TALLY_CLOUD_ENTITLEMENT_PUBKEY"] ?? ""
        if !envURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self.config = MobileCloudConfig(cloudURL: envURL, entitlementPubkeyB64: envPubkey)
        } else {
            self.config = DingPinTransportBridge.cloudConfig
        }
        restoreCachedSession()
    }

    private var stableInstallationID: String {
        if let saved = UserDefaults.standard.string(forKey: Self.installationIDKey), !saved.isEmpty {
            return saved
        }
        let fresh = "ios-\((UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString).lowercased())"
        UserDefaults.standard.set(fresh, forKey: Self.installationIDKey)
        return fresh
    }

    public func bootstrap() {
        guard isCloudEnabled, isLoggedIn else { return }
        Task { [weak self] in
            await self?.refreshAll()
        }
    }

    // MARK: - Auth (`tally-cloud:password-v3`)

    public func registerWithPassword(username: String, password: String) async -> Bool {
        await authenticatePassword(identifier: username, password: password, isRegister: true)
    }

    public func loginWithPassword(identifier: String, password: String) async -> Bool {
        await authenticatePassword(identifier: identifier, password: password, isRegister: false)
    }

    private func authenticatePassword(identifier: String, password: String, isRegister: Bool) async -> Bool {
        let clean = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !password.isEmpty else {
            errorMessage = "请输入用户名与密码"
            return false
        }
        if isRegister {
            guard clean.range(of: #"^[a-zA-Z0-9_]{4,32}$"#, options: .regularExpression) != nil else {
                errorMessage = "用户名需为 4-32 位字母、数字或下划线"
                return false
            }
            guard password.count >= 6 && password.count <= 18 else {
                errorMessage = "密码长度需为 6-18 位"
                return false
            }
        } else {
            guard password.count >= 6 else {
                errorMessage = "密码长度至少 6 位"
                return false
            }
        }
        errorMessage = nil
        statusBanner = nil
        isBusy = true
        defer { isBusy = false }

        struct Req: Encodable {
            let username: String
            let password: String
            let client_id: String
            let installation_id: String
            let device_name: String
            let app_version: String
        }
        struct Resp: Decodable {
            let token: String
            let account_id: String
            let device_id: String
        }

        do {
            let resp: Resp = try await requestJSON(
                method: "POST",
                path: isRegister ? "/v1/auth/register" : "/v1/auth/login",
                body: Req(
                    username: clean.lowercased(),
                    password: password,
                    client_id: "tally.ios",
                    installation_id: stableInstallationID,
                    device_name: UIDevice.current.name,
                    app_version: AppUpdateService.currentVersion
                ),
                authorized: false
            )
            accessToken = resp.token
            let profile = MobileCloudUserProfile(id: resp.account_id, displayName: clean, identifier: clean)
            user = profile
            CloudKeychainStore.save(resp.token, account: "access_token")
            if let data = try? JSONEncoder().encode(profile), let str = String(data: data, encoding: .utf8) {
                CloudKeychainStore.save(str, account: "user_profile")
            }
            await refreshAll()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    public func bindHostWithCode(
        _ bindingCode: String,
        displayName: String? = nil,
        replaceHostID: String? = nil
    ) async -> MobileBindHostResult {
        let clean = bindingCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isCloudEnabled, isLoggedIn, !clean.isEmpty, let token = accessToken, !token.isEmpty else {
            return .failed("云端账号未登录或绑定码无效")
        }
        struct Req: Encodable {
            let binding_code: String
            let display_name: String?
            let replace_host_id: String?
        }
        struct HintsDTO: Decodable {
            let device_code: String?
        }
        struct ConflictHostDTO: Decodable {
            let host_id: String
            let display_name: String
            let platform: String?
            let online: Bool?
            let connection_hints: HintsDTO?
        }
        struct ConflictResp: Decodable {
            let code: String?
            let error: String?
            let limit: Int?
            let max_bound_hosts: Int?
            let active_count: Int?
            let plan_id: String?
            let active_hosts: [ConflictHostDTO]?
        }
        let cleanName = displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanReplace = replaceHostID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let reqBody = Req(
            binding_code: clean,
            display_name: (cleanName?.isEmpty == false) ? cleanName : nil,
            replace_host_id: (cleanReplace?.isEmpty == false) ? cleanReplace : nil
        )
        guard let bodyData = try? JSONEncoder().encode(reqBody),
              let bodyStr = String(data: bodyData, encoding: .utf8)
        else { return .failed("请求编码失败") }

        let wire = await DingPinTransportBridge.cloudHTTPRequest(
            method: "POST",
            url: config.cloudURL + "/v1/products/tally/hosts/bind",
            headers: [
                "Authorization": "Bearer \(token)",
                "Content-Type": "application/json",
                "Idempotency-Key": UUID().uuidString
            ],
            body: bodyStr
        )
        guard wire.status > 0 else {
            let msg = "连接云端失败：\(wire.error)"
            errorMessage = msg
            return .failed(msg)
        }
        let data = Data(wire.body.utf8)
        if (200..<300).contains(wire.status) {
            statusBanner = "电脑端已绑定到云端账号"
            errorMessage = nil
            await syncBoundHosts()
            return .bound
        }
        if wire.status == 409,
           let parsed = try? JSONDecoder().decode(ConflictResp.self, from: data),
           (parsed.code == "host_quota_exceeded" || parsed.error == "host_quota_exceeded") {
            let maxH = max(1, parsed.max_bound_hosts ?? parsed.limit ?? effectiveMaxBoundHosts)
            let activeC = max(0, parsed.active_count ?? (parsed.active_hosts?.count ?? maxH))
            let hosts = (parsed.active_hosts ?? []).map { h in
                MobileBoundHostQuotaConflictItem(
                    hostID: h.host_id,
                    displayName: h.display_name,
                    platform: h.platform ?? "macos",
                    deviceCode: h.connection_hints?.device_code ?? "",
                    online: h.online ?? false
                )
            }
            errorMessage = nil
            return .quotaExceeded(MobileBindHostQuotaConflict(
                maxBoundHosts: maxH,
                activeCount: activeC,
                planID: parsed.plan_id ?? entitlement.plan.rawValue,
                activeHosts: hosts
            ))
        }
        let errBody = try? JSONDecoder().decode(MobileCloudErrorBody.self, from: data)
        let rawCode = errBody?.code ?? errBody?.error ?? ""
        let msg = Self.localizedError(code: rawCode, fallback: errBody?.message ?? errBody?.detail, status: wire.status)
        errorMessage = msg
        return .failed(msg)
    }

    public func refreshAll() async {
        guard isCloudEnabled, isLoggedIn else { return }
        await fetchMe()
        await fetchEntitlement()
        await fetchOffers()
        await syncBoundHosts()
    }

    public func fetchOffers() async {
        guard isCloudEnabled else { return }
        struct OffersResp: Decodable {
            let offers: [MobileCloudOfferItem]
        }
        if let resp: OffersResp = try? await requestJSON(
            method: "GET",
            path: "/v1/products/tally/offers?platform=ios",
            authorized: false
        ) {
            offers = resp.offers
        }
    }

    public func redeemCode(_ rawCode: String) async -> Bool {
        let normalized = rawCode
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .uppercased()
        guard normalized.count >= 8 else {
            errorMessage = "请输入完整的 Pro 兑换卡密（TALLY-PRO-...）"
            return false
        }
        isBusy = true
        errorMessage = nil
        statusBanner = nil
        defer { isBusy = false }
        struct RedeemReq: Encodable { let code: String }
        do {
            let snap: LiveEntitlementSnapshot = try await requestJSON(
                method: "POST",
                path: "/v1/products/tally/redemptions",
                body: RedeemReq(code: normalized),
                extraHeaders: ["Idempotency-Key": UUID().uuidString],
                authorized: true
            )
            applyLiveSnapshot(snap)
            await syncBoundHosts()
            statusBanner = planExpiresAtText.isEmpty ? "已升级为 Tally Pro 会员" : "已升级为 Pro 会员（有效期至 \(planExpiresAtText)）"
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    public func createEpayOrder(offerID: String, paymentMethod: String) async -> MobileCloudOrderResponse? {
        guard isCloudEnabled, isLoggedIn else { return nil }
        isBusy = true
        errorMessage = nil
        statusBanner = nil
        defer { isBusy = false }
        struct OrderReq: Encodable {
            let offer_id: String
            let channel: String
            let payment_method: String
        }
        do {
            let order: MobileCloudOrderResponse = try await requestJSON(
                method: "POST",
                path: "/v1/products/tally/orders",
                body: OrderReq(offer_id: offerID, channel: "epay", payment_method: paymentMethod),
                extraHeaders: ["Idempotency-Key": UUID().uuidString],
                authorized: true
            )
            activeCheckoutOrder = order
            return order
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    public func pollOrderPaid(orderID: String) async -> Bool {
        guard isCloudEnabled, isLoggedIn, !orderID.isEmpty,
              let encoded = orderID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
        else { return false }
        guard let order: MobileCloudOrderResponse = try? await requestJSON(
            method: "GET",
            path: "/v1/products/tally/orders/\(encoded)",
            authorized: true
        ) else { return false }
        if order.status.lowercased() == "paid" {
            activeCheckoutOrder = nil
            await refreshAll()
            statusBanner = "支付成功，Tally Pro 会员已生效！"
            return true
        }
        return false
    }

    public func verifyOrderPayment(orderID: String) async -> Bool {
        guard isCloudEnabled, isLoggedIn, !orderID.isEmpty,
              let encoded = orderID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
        else { return false }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        struct VerifyResp: Decodable {
            let order: MobileCloudOrderResponse
            let synced: Bool?
        }
        do {
            let res: VerifyResp = try await requestJSON(
                method: "POST",
                path: "/v1/products/tally/orders/\(encoded)/verify",
                body: EmptyBody(),
                authorized: true
            )
            if res.order.status.lowercased() == "paid" {
                activeCheckoutOrder = nil
                await refreshAll()
                statusBanner = "支付核验通过，Tally Pro 会员已生效！"
                return true
            }
            errorMessage = "暂未收到支付成功回执，如已完成付款请 3 秒后重试"
            return false
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    public func clearActiveCheckoutOrder() {
        activeCheckoutOrder = nil
    }

    public func logout() async {
        stopRelayLease()
        if isCloudEnabled, !(accessToken?.isEmpty ?? true) {
            struct EmptyResp: Decodable {}
            let _: EmptyResp? = try? await requestJSON(method: "POST", path: "/v1/auth/logout", authorized: true)
        }
        clearSession()
    }

    // MARK: - Cloud Zero-QR Session Grant (`sgt_...`) & Optional Pro Relay Lease

    public struct MobileCloudConnectAuth: Sendable {
        public let grantToken: String
        public let relayActive: Bool
        public let failure: CloudConnectFailureKind
        public let failureDetail: String

        public init(
            grantToken: String = "",
            relayActive: Bool = false,
            failure: CloudConnectFailureKind = .none,
            failureDetail: String = ""
        ) {
            self.grantToken = grantToken
            self.relayActive = relayActive
            self.failure = failure
            self.failureDetail = failureDetail
        }
    }

    public func prepareCloudSessionForConnect(
        targetEndpointOrCode: String,
        remoteDeviceID: String,
        allowRelay: Bool = true,
        cloudHostID: String = "",
        endpointID: String = ""
    ) async -> MobileCloudConnectAuth {
        stopRelayLease()
        guard isCloudEnabled, isLoggedIn else { return MobileCloudConnectAuth() }
        if syncedDevices.isEmpty {
            await syncBoundHosts()
        }
        let cleanTarget = targetEndpointOrCode.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDigits = cleanTarget.filter(\.isNumber)
        let cleanHostID = cloudHostID.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanEp = endpointID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (cleanTarget.count == 64 ? cleanTarget : "")
            : endpointID.trimmingCharacters(in: .whitespacesAndNewlines)
        let matchedHost = syncedDevices.first(where: {
            (!cleanHostID.isEmpty && $0.hostID == cleanHostID) ||
            (cleanEp.count == 64 && $0.endpointID.caseInsensitiveCompare(cleanEp) == .orderedSame) ||
            (cleanDigits.count == 9 && $0.deviceCode.filter(\.isNumber) == cleanDigits) ||
            (!remoteDeviceID.isEmpty && ($0.deviceID == remoteDeviceID || $0.hostID == remoteDeviceID))
        })

        guard let host = matchedHost, !host.hostID.isEmpty, host.endpointID.count == 64 else {
            return MobileCloudConnectAuth()
        }

        let canRelay = allowRelay && entitlement.features.proRelay
        struct SessionReq: Encodable {
            let host_id: String
            let scope: String
            let network_mode: String
        }
        struct SessionResp: Decodable {
            let session_id: String
            let grant_token: String?
        }

        let sessionWire = await requestAuthorizedJSONWire(
            method: "POST",
            path: "/v1/products/tally/sessions",
            body: SessionReq(host_id: host.hostID, scope: "control", network_mode: canRelay ? "relay" : "direct")
        )
        guard (200..<300).contains(sessionWire.status) else {
            if sessionWire.status == 401 {
                clearSession()
            }
            return MobileCloudConnectAuth(
                failure: ConnectionFailurePolicy.classifyCloudError(
                    httpCode: sessionWire.status,
                    responseBody: sessionWire.body,
                    matchedHostOnline: host.online,
                    isRelayLease: false
                ),
                failureDetail: sessionWire.error
            )
        }
        guard let ses = try? JSONDecoder().decode(SessionResp.self, from: Data(sessionWire.body.utf8)) else {
            return MobileCloudConnectAuth(failure: .sessionFailed)
        }

        let grant = ses.grant_token ?? ""
        activeSessionID = ses.session_id

        var relayActive = false
        var leaseFailure: CloudConnectFailureKind = .none
        var leaseDetail = ""
        if canRelay {
            if let mobileEp = deviceIdentityProvider?().endpointID, mobileEp.count == 64 {
                let leaseResult = await leaseMobileRelayOnce(
                    mobileEp: mobileEp,
                    hostEp: host.endpointID,
                    hostID: host.hostID,
                    sessionID: ses.session_id,
                    matchedHostOnline: host.online
                )
                relayActive = leaseResult.ok
                leaseFailure = leaseResult.failure
                leaseDetail = leaseResult.detail
                if relayActive {
                    relayLeaseTask = Task { @MainActor [weak self] in
                        while let self, !Task.isCancelled, !self.activeSessionID.isEmpty {
                            try? await Task.sleep(for: .seconds(35))
                            if Task.isCancelled { break }
                            struct EmptyResp: Decodable {}
                            let _: EmptyResp? = try? await self.requestJSON(
                                method: "POST",
                                path: "/v1/products/tally/sessions/\(self.activeSessionID)/renew",
                                authorized: true
                            )
                            _ = await self.leaseMobileRelayOnce(
                                mobileEp: mobileEp,
                                hostEp: host.endpointID,
                                hostID: host.hostID,
                                sessionID: self.activeSessionID,
                                matchedHostOnline: host.online
                            )
                        }
                    }
                }
            } else {
                leaseFailure = .relayLeaseFailed
            }
        }
        return MobileCloudConnectAuth(
            grantToken: grant,
            relayActive: relayActive,
            failure: (canRelay && !relayActive) ? leaseFailure : .none,
            failureDetail: (canRelay && !relayActive) ? leaseDetail : ""
        )
    }

    public func startRelayLeaseIfEligible(hostID: String, hostEndpointID: String) async {
        _ = await prepareCloudSessionForConnect(
            targetEndpointOrCode: hostEndpointID,
            remoteDeviceID: hostID,
            allowRelay: true
        )
    }

    public func stopRelayLease() {
        relayLeaseTask?.cancel()
        relayLeaseTask = nil
        activeSessionID = ""
        activeRelayTicket = ""
    }

    private func leaseMobileRelayOnce(
        mobileEp: String,
        hostEp: String,
        hostID: String,
        sessionID: String,
        matchedHostOnline: Bool
    ) async -> (ok: Bool, failure: CloudConnectFailureKind, detail: String) {
        struct LeaseReq: Encodable {
            let endpoint: String
            let host: String
            let host_id: String
            let session_id: String
            let ticket: String?
        }
        struct LeaseResp: Decodable {
            let ticket: String
            let ttl_seconds: Int
            let relay_url: String
            let relay_urls: [String]?
            let udp_relay_enabled: Bool?
            let udp_relay_port: Int?
        }
        let renewTicket = activeRelayTicket.isEmpty ? nil : activeRelayTicket
        let wire = await requestAuthorizedJSONWire(
            method: "POST",
            path: "/v1/products/tally/relay/lease",
            body: LeaseReq(endpoint: mobileEp, host: hostEp, host_id: hostID, session_id: sessionID, ticket: renewTicket)
        )
        guard (200..<300).contains(wire.status) else {
            if wire.status == 401 {
                clearSession()
            }
            return (
                false,
                ConnectionFailurePolicy.classifyCloudError(
                    httpCode: wire.status,
                    responseBody: wire.body,
                    matchedHostOnline: matchedHostOnline,
                    isRelayLease: true
                ),
                wire.error
            )
        }
        guard let lease = try? JSONDecoder().decode(LeaseResp.self, from: Data(wire.body.utf8)) else {
            return (false, .relayLeaseFailed, "")
        }
        let leasedRelay = lease.relay_url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !leasedRelay.isEmpty else {
            return (false, .relayLeaseFailed, "")
        }
        let leasedPool: [String] = {
            var out: [String] = [leasedRelay]
            for item in (lease.relay_urls ?? []) {
                let c = item.trimmingCharacters(in: .whitespacesAndNewlines)
                if !c.isEmpty && !out.contains(c) { out.append(c) }
            }
            return out
        }()
        let udpEnabled = lease.udp_relay_enabled ?? true
        let udpPort = udpEnabled ? max(0, min(65535, lease.udp_relay_port ?? 7842)) : 0
        let changed = (lease.ticket != activeRelayTicket)
            || (relayToken?.relayURL != leasedRelay)
            || (relayToken?.relayURLs != leasedPool)
            || (relayToken?.udpRelayEnabled != udpEnabled)
            || (relayToken?.udpRelayPort != udpPort)
        activeRelayTicket = lease.ticket
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let token = MobileRelayTokenResponse(
            coordURL: "",
            relayURL: leasedRelay,
            relayURLs: leasedPool,
            relayAuthToken: lease.ticket,
            relayProfile: .pro,
            pushQuotaToken: "",
            expiresAtMs: nowMs + Int64(max(10, lease.ttl_seconds)) * 1000,
            udpRelayEnabled: udpEnabled,
            udpRelayPort: udpPort
        )
        relayToken = token
        if changed {
            onRelayTokenUpdated?(token)
        }
        return (true, .none, "")
    }

    private func requestAuthorizedJSONWire<B: Encodable>(
        method: String,
        path: String,
        body: B?,
        timeoutMs: Int = 15_000
    ) async -> (status: Int, body: String, error: String) {
        guard let token = accessToken, !token.isEmpty else {
            return (401, "", "登录状态已失效，请重新登录")
        }
        var headers = ["Authorization": "Bearer \(token)"]
        var bodyStr: String? = nil
        if let body {
            headers["Content-Type"] = "application/json"
            if let data = try? JSONEncoder().encode(body) {
                bodyStr = String(data: data, encoding: .utf8)
            }
        }
        let wire = await DingPinTransportBridge.cloudHTTPRequest(
            method: method,
            url: config.cloudURL + path,
            headers: headers,
            body: bodyStr,
            timeoutMs: timeoutMs
        )
        return (wire.status, wire.body, wire.error)
    }

    // MARK: - Sync Helpers

    private func fetchMe() async {
        struct MeResp: Decodable {
            let account_id: String
            let masked_email: String
        }
        guard let me: MeResp = try? await requestJSON(method: "GET", path: "/v1/me", authorized: true) else { return }
        let profile = MobileCloudUserProfile(id: me.account_id, displayName: me.masked_email, identifier: me.masked_email)
        user = profile
        if let data = try? JSONEncoder().encode(profile), let str = String(data: data, encoding: .utf8) {
            CloudKeychainStore.save(str, account: "user_profile")
        }
    }

    private struct LiveNetworkDTO: Codable {
        let coord_url: String?
        let direct_domains: [String]?
    }

    private struct LiveEntitlementSnapshot: Codable {
        let product_id: String
        let plan_id: String
        let status: String
        let expires_at: String?
        let trial_available: Bool?
        let capabilities: [String: Bool]?
        let quotas: [String: Int]?
        let network: LiveNetworkDTO?
    }

    private func fetchEntitlement() async {
        guard let snap: LiveEntitlementSnapshot = try? await requestJSON(
            method: "GET",
            path: "/v1/products/tally/entitlements",
            authorized: true
        ) else { return }
        applyLiveSnapshot(snap)
    }

    private func applyLiveSnapshot(_ snap: LiveEntitlementSnapshot) {
        let isProPlan = snap.plan_id.lowercased() == "pro" && ["active", "trialing"].contains(snap.status.lowercased())
        trialAvailable = snap.trial_available ?? false
        let hostedRelay = snap.capabilities?["hosted_relay"] ?? isProPlan
        let hostedAlerts = snap.capabilities?["hosted_alerts"] ?? isProPlan
        let highFPS = snap.capabilities?["high_fps"] ?? true
        let highFPSLimitedFree = snap.capabilities?["high_fps_limited_free"] ?? false
        let maxHosts = snap.quotas?["max_bound_hosts"] ?? (isProPlan ? 4 : 1)
        maxBoundHosts = max(1, maxHosts)
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        planExpiresAtText = Self.formatExpiryDate(snap.expires_at)

        entitlement = MobileEntitlementPayload(
            schemaVersion: 1,
            userID: user?.id ?? "",
            plan: isProPlan ? .pro : .free,
            planStatus: snap.status,
            periodEndMs: Self.parseISO8601Ms(snap.expires_at) ?? 0,
            issuedAtMs: nowMs,
            expiresAtMs: nowMs + 86_400_000,
            graceUntilMs: nowMs + 3 * 86_400_000,
            features: MobileEntitlementFeatures(
                managedAI: true,
                managedSTT: true,
                proRelay: hostedRelay,
                accountDeviceSync: true,
                cloudBlindPush: hostedAlerts,
                mobileTeleprompter: true,
                highFPS: highFPS,
                highFPSLimitedFree: highFPSLimitedFree
            ),
            limits: MobileEntitlementLimits(
                maxSyncedHosts: maxHosts,
                maxSyncedMobiles: isProPlan ? 5 : 2,
                relayProfile: hostedRelay ? .pro : .economy,
                relayMaxBitrateBps: hostedRelay ? 6_000_000 : 1_500_000,
                relayMaxFPS: hostedRelay ? 60 : 20,
                relayMaxLongEdge: hostedRelay ? 2560 : 1600,
                dailyRemoteCommands: isProPlan ? 9999 : 20,
                dailyPushLimit: isProPlan ? 1000 : 30,
                teleprompterFreeMinutes: isProPlan ? 9999 : 5
            ),
            usage: MobileEntitlementUsage(
                aiCreditsUsed: 0,
                aiCreditsTotal: isProPlan ? 1000 : 30,
                sttMinutesUsed: 0,
                sttMinutesTotal: isProPlan ? 600 : 30,
                remoteCommandsToday: 0,
                syncedDevicesCount: max(1, syncedDevices.count)
            )
        )
        if let network = snap.network {
            let resolved = (
                coordURL: (network.coord_url ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                directDomains: network.direct_domains ?? []
            )
            latestNetworkConfig = resolved
            onNetworkConfigUpdated?(resolved.coordURL, resolved.directDomains)
        }
        if let data = try? JSONEncoder().encode(snap) {
            UserDefaults.standard.set(data, forKey: Self.cachedEntitlementKey)
        }
    }

    public struct CloudInboxAlertItem: Decodable, Sendable, Identifiable {
        public let id: String
        public let host_name: String?
        public let session_id: String?
        public let agent_name: String?
        public let project_name: String?
        public let phase: String?
        public let title: String?
        public let body: String?
        public let occurred_at_ms: Int64?
    }

    public func claimFreeTrial() async -> Bool {
        guard isCloudEnabled, isLoggedIn else { return false }
        isBusy = true
        errorMessage = nil
        statusBanner = nil
        defer { isBusy = false }
        struct TrialReq: Encodable { let offer_id: String }
        let wire = await requestAuthorizedJSONWire(
            method: "POST",
            path: "/v1/products/tally/trials",
            body: TrialReq(offer_id: "trial")
        )
        if (200..<300).contains(wire.status) {
            trialAvailable = false
            statusBanner = "7 天 Pro 免费体验已生效！"
            await refreshAll()
            return true
        }
        errorMessage = wire.error.isEmpty ? "试用领取失败，请稍后重试" : wire.error
        return false
    }

    public func fetchOfflineInboxAlerts(
        sinceMs: Int64 = 0,
        waitSeconds: Int = 0,
        phases: String = ""
    ) async -> [CloudInboxAlertItem] {
        guard isCloudEnabled, isLoggedIn else { return [] }
        struct Resp: Decodable { let alerts: [CloudInboxAlertItem]? }
        let clampedWait = max(0, min(30, waitSeconds))
        var path = "/v1/tally/inbox-alerts?since_ms=\(max(0, sinceMs))&unread_only=true&limit=20"
        if clampedWait > 0 {
            path += "&wait_seconds=\(clampedWait)"
        }
        let cleanPhases = phases.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanPhases.isEmpty {
            path += "&phases=\(cleanPhases)"
        }
        let wire = await requestAuthorizedJSONWire(
            method: "GET",
            path: path,
            body: Optional<String>.none,
            timeoutMs: clampedWait > 0 ? (clampedWait + 10) * 1000 : 15_000
        )
        guard (200..<300).contains(wire.status),
              let resp = try? JSONDecoder().decode(Resp.self, from: Data(wire.body.utf8))
        else { return [] }
        return resp.alerts ?? []
    }

    public func ackOfflineInboxAlerts(_ ids: [String]) async {
        guard !ids.isEmpty, isCloudEnabled, isLoggedIn else { return }
        struct AckReq: Encodable { let alert_ids: [String] }
        _ = await requestAuthorizedJSONWire(
            method: "POST",
            path: "/v1/tally/inbox-alerts/ack",
            body: AckReq(alert_ids: ids)
        )
    }

    public func syncBoundHosts() async {
        struct HintsDTO: Decodable {
            let direct_addrs: [String]?
            let tailscale_ip: String?
            let device_code: String?
        }
        struct HostDTO: Decodable {
            let host_id: String
            let host_device_id: String
            let platform: String
            let display_name: String
            let status: String
            let quota_state: String?
            let endpoint_id: String
            let connection_hints: HintsDTO?
            let online: Bool?
        }
        struct SeatsDTO: Decodable {
            let used: Int?
            let limit: Int?
        }
        struct HostsResp: Decodable {
            let hosts: [HostDTO]
            let seats: SeatsDTO?
            let max_bound_hosts: Int?
            let active_count: Int?
        }

        guard let resp: HostsResp = try? await requestJSON(
            method: "GET",
            path: "/v1/products/tally/hosts",
            authorized: true
        ) else { return }

        let items = resp.hosts.map { h in
            let qState = h.quota_state ?? (h.status == "suspended" ? "frozen_over_quota" : "active")
            return MobileCloudDeviceItem(
                deviceID: h.host_device_id,
                hostID: h.host_id,
                endpointID: h.endpoint_id,
                deviceCode: h.connection_hints?.device_code ?? "",
                deviceName: h.display_name,
                platform: h.platform,
                deviceRole: "host",
                lanHint: h.connection_hints?.direct_addrs?.first ?? "",
                tailscaleIP: h.connection_hints?.tailscale_ip ?? "",
                online: h.online ?? (h.status == "active"),
                quotaState: qState
            )
        }
        maxBoundHosts = max(1, resp.max_bound_hosts ?? resp.seats?.limit ?? entitlement.limits.maxSyncedHosts)
        activeHostCount = max(0, resp.active_count ?? resp.seats?.used ?? items.filter { !$0.isFrozenOverQuota }.count)
        syncedDevices = items
        onDevicesSynced?(items)
    }

    public func unbindHost(hostID: String) async -> Bool {
        let clean = hostID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isCloudEnabled, isLoggedIn, !clean.isEmpty,
              let encoded = clean.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
        else { return false }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        struct EmptyResp: Decodable {}
        do {
            let _: EmptyResp = try await requestJSON(
                method: "DELETE",
                path: "/v1/products/tally/hosts/\(encoded)",
                authorized: true
            )
            await syncBoundHosts()
            statusBanner = "已解绑该电脑并释放配额"
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    public func activateHost(hostID: String) async -> Bool {
        let clean = hostID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isCloudEnabled, isLoggedIn, !clean.isEmpty,
              let encoded = clean.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
        else { return false }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        struct EmptyResp: Decodable {}
        do {
            let _: EmptyResp = try await requestJSON(
                method: "POST",
                path: "/v1/products/tally/hosts/\(encoded)/activate",
                body: EmptyBody(),
                authorized: true
            )
            await syncBoundHosts()
            statusBanner = "已设为当前生效设备"
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    private func restoreCachedSession() {
        guard isCloudEnabled else { return }
        accessToken = CloudKeychainStore.load(account: "access_token")
        if let uStr = CloudKeychainStore.load(account: "user_profile"),
           let uData = uStr.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(MobileCloudUserProfile.self, from: uData) {
            user = decoded
        }
        if let cached = UserDefaults.standard.data(forKey: Self.cachedEntitlementKey),
           let snap = try? JSONDecoder().decode(LiveEntitlementSnapshot.self, from: cached) {
            applyLiveSnapshot(snap)
        }
    }

    private func clearSession() {
        accessToken = nil
        user = nil
        relayToken = nil
        syncedDevices = []
        maxBoundHosts = 1
        activeHostCount = 0
        planExpiresAtText = ""
        entitlement = .freeFallback()
        latestNetworkConfig = nil
        errorMessage = nil
        statusBanner = nil
        UserDefaults.standard.removeObject(forKey: Self.cachedEntitlementKey)
        for key in ["access_token", "refresh_token", "user_profile", "entitlement_envelope"] {
            CloudKeychainStore.delete(account: key)
        }
        onSessionCleared?()
        onRelayTokenUpdated?(nil)
    }

    // MARK: - Pinned HTTPS via Rust openuu_cloud_http_request_json

    private struct EmptyBody: Encodable {}

    private func requestJSON<R: Decodable>(
        method: String,
        path: String,
        extraHeaders: [String: String] = [:],
        authorized: Bool
    ) async throws -> R {
        try await requestJSON(
            method: method,
            path: path,
            body: Optional<EmptyBody>.none,
            extraHeaders: extraHeaders,
            authorized: authorized
        )
    }

    private func requestJSON<B: Encodable, R: Decodable>(
        method: String,
        path: String,
        body: B?,
        extraHeaders: [String: String] = [:],
        authorized: Bool
    ) async throws -> R {
        var headers = extraHeaders
        if authorized {
            guard let token = accessToken, !token.isEmpty else {
                throw NSError(domain: "TallyCloud", code: 401, userInfo: [NSLocalizedDescriptionKey: "登录状态已失效，请重新登录"])
            }
            headers["Authorization"] = "Bearer \(token)"
        }
        var bodyStr: String? = nil
        if let body {
            headers["Content-Type"] = "application/json"
            let data = try JSONEncoder().encode(body)
            bodyStr = String(data: data, encoding: .utf8)
        }
        let wire = await DingPinTransportBridge.cloudHTTPRequest(
            method: method,
            url: config.cloudURL + path,
            headers: headers,
            body: bodyStr
        )
        guard wire.status > 0 else {
            throw NSError(domain: "TallyCloud", code: 0, userInfo: [NSLocalizedDescriptionKey: "连接云端失败：\(wire.error)"])
        }
        let data = Data(wire.body.utf8)
        if (200..<300).contains(wire.status) {
            if let decoded = try? JSONDecoder().decode(R.self, from: data) {
                return decoded
            }
            if let empty = try? JSONDecoder().decode(R.self, from: Data("{}".utf8)) {
                return empty
            }
            throw NSError(domain: "TallyCloud", code: wire.status, userInfo: [NSLocalizedDescriptionKey: "云端返回格式异常"])
        }
        let errBody = try? JSONDecoder().decode(MobileCloudErrorBody.self, from: data)
        let rawCode = errBody?.code ?? errBody?.error ?? ""
        let msg = Self.localizedError(code: rawCode, fallback: errBody?.message ?? errBody?.detail, status: wire.status)
        if wire.status == 401 && authorized {
            clearSession()
        }
        throw NSError(domain: "TallyCloud", code: wire.status, userInfo: [NSLocalizedDescriptionKey: msg])
    }

    private static func localizedError(code: String, fallback: String?, status: Int) -> String {
        switch code {
        case "invalid_credentials": return "用户名或密码错误"
        case "username_taken": return "该用户名已被注册，请直接登录"
        case "invalid_password": return "密码需为 6-18 位且不能与用户名相同"
        case "validation_error": return "用户名需 4-32 位字母/数字/下划线，密码需 6-18 位"
        case "too_many_attempts", "rate_limited": return "操作过于频繁，请稍后再试"
        default:
            if let fallback, !fallback.isEmpty { return fallback }
            return code.isEmpty ? "请求失败 (HTTP \(status))" : "\(code) (HTTP \(status))"
        }
    }

    private static func parseISO8601Ms(_ raw: String?) -> Int64? {
        guard let raw, !raw.isEmpty else { return nil }
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = fmt.date(from: raw) { return Int64(d.timeIntervalSince1970 * 1000) }
        fmt.formatOptions = [.withInternetDateTime]
        if let d = fmt.date(from: raw) { return Int64(d.timeIntervalSince1970 * 1000) }
        return nil
    }

    private static func formatExpiryDate(_ raw: String?) -> String {
        guard let ms = parseISO8601Ms(raw), ms > 0 else { return "" }
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        return df.string(from: Date(timeIntervalSince1970: Double(ms) / 1000.0))
    }
}
