import Foundation

public enum CloudAccountError: Error, LocalizedError, Sendable {
    case cloudNotConfigured
    case unauthenticated
    case quotaExhausted(String)
    case serverError(Int, String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .cloudNotConfigured:
            return "未配置 Tally Cloud 服务地址。"
        case .unauthenticated:
            return "登录状态已失效，请重新登录。"
        case let .quotaExhausted(msg):
            return msg.isEmpty ? "托管额度已用完，请兑换卡密或切换至自带 API Key / 本地模式。" : msg
        case let .serverError(_, msg):
            return msg
        case .invalidResponse:
            return "云端返回数据格式异常。"
        }
    }
}

public struct DesktopCloudOfferItem: Codable, Sendable, Equatable, Identifiable {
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

public struct DesktopCloudOrderResponse: Codable, Sendable, Equatable {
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

    enum CodingKeys: String, CodingKey {
        case orderID = "order_id"
        case offerID = "offer_id"
        case planID = "plan_id"
        case channel, currency, status
        case paymentMethod = "payment_method"
        case amountMinor = "amount_minor"
        case durationDays = "duration_days"
        case checkoutURL = "checkout_url"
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
    }
}

/// Manages native Tally Cloud authentication (`tally-cloud` password API),
/// live Free/Pro entitlements, dynamic coordinator/direct-domain routing, V1 Pro redemption codes,
/// device/host sync, and 55s Pro relay leases.
@Observable
@MainActor
public final class CloudAccountManager {
    public let config: CloudConfig
    public let enableHostSync: Bool
    private let defaultsKeyPrefix: String
    private let httpRequestHandler: CloudHTTPRequestHandler
    public private(set) var user: CloudUserProfile?
    public private(set) var signedEnvelope: SignedEntitlementEnvelope?
    public private(set) var evaluation: EntitlementEvaluation?
    public private(set) var relayToken: RelayTokenResponse?
    public private(set) var syncedDevices: [CloudDeviceItem] = []
    public private(set) var offers: [DesktopCloudOfferItem] = []
    public private(set) var activeCheckoutOrder: DesktopCloudOrderResponse?
    public var epayOffers: [DesktopCloudOfferItem] { offers.filter(\.isEpay) }
    public private(set) var maxBoundHosts: Int = 1
    public private(set) var activeHostCount: Int = 0
    public private(set) var currentHostQuotaState: String = "active"
    public var pendingHostQuotaExceeded: HostQuotaExceededInfo?
    public private(set) var redeemHistory: [CloudRedeemRecord] = []
    public private(set) var cloudDeviceID: String = ""
    public private(set) var boundHostID: String = ""
    public private(set) var latestBindingCode: String = ""
    public private(set) var planExpiresAtText: String = ""
    public private(set) var trialAvailable: Bool = false

    public var isBusy: Bool = false
    public var isActivelyStreamingVideo: Bool = false
    public var statusMessage: String = ""
    public var errorMessage: String?

    public var qrTicket: String = ""
    public var qrURI: String = ""
    public var otpChallengeID: String = ""

    public var onRelayTokenUpdated: (@MainActor (RelayTokenResponse?) -> Void)?
    public var onCloudNetworkConfigUpdated: (@MainActor (CloudNetworkConfig) -> Void)?
    public var onCloudSessionCleared: (@MainActor () -> Void)?
    public var onCloudAuthContextUpdated: (@MainActor (_ cloudURL: String, _ accessToken: String) -> Void)?
    public private(set) var latestNetworkConfig: CloudNetworkConfig?
    public var deviceRegistrationProvider: (@MainActor () -> CloudDeviceRegistration)?
    public var isHostRunningProvider: (@MainActor () -> Bool)?

    private let secretStore: KeychainSecretStore
    private var accessToken: String = ""
    private var refreshToken: String = ""
    private var currentRelayTicket: String = ""
    private var isSelfRegisteringHost: Bool = false
    private var lastSelfRegisteredFingerprint: String = ""
    private var dismissedHostQuotaPrompt: Bool = false
    private var periodicRefreshTask: Task<Void, Never>?
    private var relayLeaseTask: Task<Void, Never>?
    private var qrPollTask: Task<Void, Never>?

    private var installationIDKey: String { "\(defaultsKeyPrefix)installation_id.v1" }
    private var cloudDeviceIDKey: String { "\(defaultsKeyPrefix)device_id.v1" }
    private var cachedEntitlementKey: String { "\(defaultsKeyPrefix)cached_entitlement_v2" }

    public init(
        config: CloudConfig? = nil,
        secretStore: KeychainSecretStore = KeychainSecretStore(),
        enableHostSync: Bool = true,
        defaultsKeyPrefix: String = "tally.cloud.",
        httpRequestHandler: CloudHTTPRequestHandler? = nil
    ) {
        self.config = config ?? PinnedCACloudTransport.shared.loadCloudConfig()
        self.enableHostSync = enableHostSync
        self.defaultsKeyPrefix = defaultsKeyPrefix
        self.httpRequestHandler = httpRequestHandler ?? { method, url, headers, body, timeoutMs in
            await PinnedCACloudTransport.shared.request(
                method: method,
                url: url,
                headers: headers,
                body: body,
                timeoutMs: timeoutMs
            )
        }
        self.secretStore = secretStore
        self.cloudDeviceID = UserDefaults.standard.string(forKey: "\(defaultsKeyPrefix)device_id.v1") ?? ""
        restorePersistedSession()
    }

    public var isFeatureEnabled: Bool { config.isEnabled }
    public var isAuthenticated: Bool { user != nil && !accessToken.isEmpty }
    public var requiresLoginGate: Bool { isFeatureEnabled && !isAuthenticated }
    public var currentPlan: MembershipPlan { evaluation?.effectivePlan ?? .free }
    public var isPro: Bool { currentPlan == .pro }
    public var isCurrentHostFrozen: Bool { currentHostQuotaState.lowercased() == "frozen_over_quota" }
    public var effectiveMaxBoundHosts: Int { max(maxBoundHosts, entitlementPayload.limits.maxSyncedHosts, 1) }

    public var entitlementPayload: EntitlementPayload {
        evaluation?.payload ?? EntitlementPayload.freeFallback(userID: user?.id ?? "")
    }

    public var currentRelayCap: EntitlementRelayCap? {
        guard isFeatureEnabled, isAuthenticated else { return nil }
        return EntitlementRelayCap.from(limits: entitlementPayload.limits)
    }

    public var managedAIBaseURL: String {
        guard isFeatureEnabled else { return "" }
        return "\(config.cloudURL)/v1/products/tally/ai/v1"
    }

    public var isOfflineGraceMode: Bool { evaluation?.isOfflineGrace ?? false }

    public func currentAccessTokenSnapshot() -> String { accessToken }

    private var stableInstallationID: String {
        if let existing = UserDefaults.standard.string(forKey: installationIDKey), !existing.isEmpty {
            return existing
        }
        let fresh = "mac-\(UUID().uuidString.lowercased())"
        UserDefaults.standard.set(fresh, forKey: installationIDKey)
        return fresh
    }

    public func startBackgroundLifecycle() {
        guard isFeatureEnabled else { return }
        periodicRefreshTask?.cancel()
        periodicRefreshTask = Task { [weak self] in
            guard let self else { return }
            if self.isAuthenticated {
                await self.syncAccountStateSilently()
            }
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                if Task.isCancelled { break }
                tick &+= 1
                guard self.isAuthenticated else { continue }
                // Keep lightweight host heartbeat alive during active remote sessions so tally-cloud
                // never marks a connected host offline; defer heavier full account sync until idle.
                if self.isHostRunningProvider?() ?? false {
                    await self.sendBoundHostHeartbeatIfBound()
                }
                if tick.isMultiple(of: 2) && !self.isActivelyStreamingVideo {
                    await self.syncAccountStateSilently()
                }
            }
        }
    }

    public func refreshAfterSystemWake() {
        guard isFeatureEnabled, isAuthenticated else { return }
        Task { [weak self] in
            guard let self, self.isAuthenticated else { return }
            if self.isHostRunningProvider?() ?? false {
                await self.sendBoundHostHeartbeatIfBound()
                if self.entitlementPayload.features.proRelay && !self.boundHostID.isEmpty {
                    await self.leaseOrRenewHostRelayOnce()
                }
            }
            if !self.isActivelyStreamingVideo {
                await self.syncAccountStateSilently()
            }
        }
    }

    public func stopBackgroundLifecycle() {
        periodicRefreshTask?.cancel()
        periodicRefreshTask = nil
        relayLeaseTask?.cancel()
        relayLeaseTask = nil
        qrPollTask?.cancel()
        qrPollTask = nil
    }

    // MARK: - Native tally-cloud Auth (Username + Password Register / Login)

    public func registerWithPassword(username: String, password: String) async throws {
        try await authenticatePassword(username: username, password: password, isRegister: true)
    }

    public func loginWithPassword(identifier: String, password: String) async throws {
        try await authenticatePassword(identifier: identifier, password: password, isRegister: false)
    }

    private func authenticatePassword(username: String, password: String, isRegister: Bool) async throws {
        try await authenticatePassword(identifier: username, password: password, isRegister: isRegister)
    }

    private func authenticatePassword(identifier: String, password: String, isRegister: Bool) async throws {
        let cleanUser = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanUser.isEmpty, !password.isEmpty else {
            throw CloudAccountError.serverError(400, "请输入用户名与密码")
        }
        if isRegister {
            guard cleanUser.range(of: #"^[a-zA-Z0-9_]{4,32}$"#, options: .regularExpression) != nil else {
                throw CloudAccountError.serverError(422, "用户名需为 4-32 位字母、数字或下划线")
            }
            guard password.count >= 6 && password.count <= 18 else {
                throw CloudAccountError.serverError(422, "密码长度需为 6-18 位")
            }
        } else {
            guard password.count >= 6 else {
                throw CloudAccountError.serverError(422, "密码长度至少 6 位")
            }
        }

        struct PasswordAuthReq: Encodable {
            let username: String
            let password: String
            let client_id: String
            let installation_id: String
            let device_name: String
            let app_version: String
        }
        struct PasswordAuthResp: Decodable {
            let token: String
            let expires_at: String?
            let account_id: String
            let device_id: String
            let product_id: String?
            let client_id: String?
        }

        isBusy = true
        errorMessage = nil
        statusMessage = ""
        defer { isBusy = false }

        let reg = deviceRegistrationProvider?()
        let hostName = reg?.deviceName.isEmpty == false ? reg!.deviceName : (Host.current().localizedName ?? "Mac")
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.2"

        let resp: PasswordAuthResp = try await requestJSON(
            method: "POST",
            path: isRegister ? "/v1/auth/register" : "/v1/auth/login",
            body: PasswordAuthReq(
                username: cleanUser.lowercased(),
                password: password,
                client_id: "tally.macos",
                installation_id: stableInstallationID,
                device_name: hostName,
                app_version: appVersion
            ),
            authenticated: false
        )

        accessToken = resp.token
        refreshToken = ""
        cloudDeviceID = resp.device_id
        UserDefaults.standard.set(resp.device_id, forKey: cloudDeviceIDKey)
        let profile = CloudUserProfile(
            id: resp.account_id,
            displayName: cleanUser,
            identifier: cleanUser
        )
        user = profile
        persistSession(token: resp.token, user: profile)
        onCloudAuthContextUpdated?(config.cloudURL, resp.token)
        statusMessage = isRegister ? "注册并登录成功" : "登录成功"
        await syncAccountStateSilently()
    }

    // Compatibility stubs for legacy OTP/QR callers
    public func sendOTP(identifier: String) async throws -> Int {
        throw CloudAccountError.serverError(404, "当前云端已启用用户名密码模式，请使用密码登录或注册")
    }

    public func verifyOTP(identifier: String, code: String) async throws {
        throw CloudAccountError.serverError(404, "当前云端已启用用户名密码模式，请使用密码登录或注册")
    }

    public func startQRLoginSession() async {
        errorMessage = "当前服务器使用用户名密码登录，请在左侧直接登录或注册。"
    }

    public func cancelQRLoginSession() {
        qrPollTask?.cancel()
        qrPollTask = nil
        qrTicket = ""
        qrURI = ""
    }

    // MARK: - V1 Pro Redemption Code (`POST /v1/products/tally/redemptions`)

    public func redeemCode(_ rawCode: String) async throws -> RedeemCodeResponse {
        let trimmed = rawCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard trimmed.count >= 8 else {
            throw CloudAccountError.serverError(400, "请输入有效的 Pro 兑换卡密（TALLY-PRO-...）")
        }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }

        struct RedeemReq: Encodable { let code: String }
        let snapshot: LiveTallyEntitlementSnapshot = try await requestJSON(
            method: "POST",
            path: "/v1/products/tally/redemptions",
            body: RedeemReq(code: trimmed),
            extraHeaders: ["Idempotency-Key": UUID().uuidString],
            authenticated: true
        )
        applyLiveEntitlementSnapshot(snapshot)
        dismissedHostQuotaPrompt = false
        pendingHostQuotaExceeded = nil
        let label = snapshot.plan_id.lowercased() == "pro" ? "Tally Pro 会员已生效" : "权益已更新"
        statusMessage = "兑换成功：\(label)"
        await ensureHostSelfRegistered(force: true)
        await refreshDevicesAndHostsSilently()
        ensureHostRelayLeaseLoopIfEligible()

        let syntheticEnv = SignedEntitlementEnvelope(payloadB64: "", signatureB64: "", keyID: "live")
        return RedeemCodeResponse(
            ok: true,
            code: trimmed,
            rewardKind: "pro_duration",
            rewardLabel: label,
            addedDays: 0,
            addedAICredits: 0,
            addedSTTMinutes: 0,
            entitlement: syntheticEnv,
            relayToken: relayToken
        )
    }

    // MARK: - Entitlements, Devices, Bound Hosts & 55s Pro Relay Lease

    public func syncAccountStateSilently() async {
        guard isFeatureEnabled, isAuthenticated else { return }
        onCloudAuthContextUpdated?(config.cloudURL, accessToken)
        await fetchMeSilently()
        await fetchLiveEntitlementsSilently()
        await fetchOffersSilently()
        guard enableHostSync else { return }
        await ensureHostSelfRegistered()
        await refreshDevicesAndHostsSilently()
        await sendBoundHostHeartbeatIfBound()
        ensureHostRelayLeaseLoopIfEligible()
    }

    public func fetchOffersSilently() async {
        guard isFeatureEnabled else { return }
        struct OffersResp: Decodable { let offers: [DesktopCloudOfferItem] }
        if let resp: OffersResp = try? await requestJSON(
            method: "GET",
            path: "/v1/products/tally/offers?platform=macos",
            authenticated: false
        ) {
            offers = resp.offers
        }
    }

    public func createEpayOrder(offerID: String, paymentMethod: String) async throws -> DesktopCloudOrderResponse {
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        struct OrderReq: Encodable {
            let offer_id: String
            let channel: String
            let payment_method: String
        }
        let order: DesktopCloudOrderResponse = try await requestJSON(
            method: "POST",
            path: "/v1/products/tally/orders",
            body: OrderReq(offer_id: offerID, channel: "epay", payment_method: paymentMethod),
            extraHeaders: ["Idempotency-Key": UUID().uuidString],
            authenticated: true
        )
        activeCheckoutOrder = order
        return order
    }

    public func verifyOrderPayment(orderID: String) async throws -> Bool {
        guard !orderID.isEmpty,
              let encoded = orderID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            return false
        }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        struct EmptyReq: Encodable {}
        struct VerifyResp: Decodable {
            let order: DesktopCloudOrderResponse
            let synced: Bool?
        }
        let resp: VerifyResp = try await requestJSON(
            method: "POST",
            path: "/v1/products/tally/orders/\(encoded)/verify",
            body: EmptyReq(),
            authenticated: true
        )
        if resp.order.status.lowercased() == "paid" {
            activeCheckoutOrder = nil
            statusMessage = "支付核验通过，Tally Pro 会员已生效！"
            await syncAccountStateSilently()
            return true
        }
        return false
    }

    public func clearActiveCheckoutOrder() {
        activeCheckoutOrder = nil
    }

    /// Automatically registers/updates this desktop host under the logged-in Tally Cloud account
    /// so mobile clients signed into the same account see "My Computers" and connect with zero QR scanning.
    /// On HTTP 409 `host_quota_exceeded`, surfaces `pendingHostQuotaExceeded` for UU-style host replacement.
    public func ensureHostSelfRegistered(force: Bool = false, replaceHostID: String? = nil) async {
        guard enableHostSync, isFeatureEnabled, isAuthenticated,
              let reg = deviceRegistrationProvider?(),
              reg.endpointID.count == 64
        else { return }
        let fingerprint = "\(reg.endpointID)|\(reg.deviceCode)|\(reg.lanHint)|\(reg.tailscaleIP)|\(reg.deviceName)"
        if !force && replaceHostID == nil && !boundHostID.isEmpty && fingerprint == lastSelfRegisteredFingerprint {
            return
        }
        if !force && replaceHostID == nil && dismissedHostQuotaPrompt {
            return
        }
        guard !isSelfRegisteringHost else { return }
        isSelfRegisteringHost = true
        defer { isSelfRegisteringHost = false }

        struct Hints: Encodable {
            let direct_addrs: [String]
            let tailscale_ip: String?
            let device_code: String?
        }
        struct SelfRegisterReq: Encodable {
            let endpoint_id: String
            let display_name: String
            let preferred_network: String
            let host_auth_version: Int
            let connection_hints: Hints
            let replace_host_id: String?
        }
        struct SelfRegisterHostResp: Decodable {
            let host_id: String
            let quota_state: String?
            let max_bound_hosts: Int?
            let active_count: Int?
        }
        struct QuotaExceededResp: Decodable {
            let code: String?
            let error: String?
            let limit: Int?
            let max_bound_hosts: Int?
            let active_count: Int?
            let plan_id: String?
            let active_hosts: [BoundHostQuotaConflictItem]?
        }

        let addrs = reg.lanHint.isEmpty ? [] : [reg.lanHint]
        let ts = reg.tailscaleIP.isEmpty ? nil : reg.tailscaleIP
        let code = reg.deviceCode.isEmpty ? nil : reg.deviceCode
        let reqBody = SelfRegisterReq(
            endpoint_id: reg.endpointID,
            display_name: reg.deviceName.isEmpty ? (Host.current().localizedName ?? "Tally Mac") : reg.deviceName,
            preferred_network: "tally",
            host_auth_version: 1,
            connection_hints: Hints(direct_addrs: addrs, tailscale_ip: ts, device_code: code),
            replace_host_id: replaceHostID
        )
        guard let bodyData = try? JSONEncoder().encode(reqBody),
              let bodyStr = String(data: bodyData, encoding: .utf8)
        else { return }

        let wire = await httpRequestHandler(
            "POST",
            config.cloudURL + "/v1/products/tally/hosts/self-register",
            [
                "Authorization": "Bearer \(accessToken)",
                "Content-Type": "application/json"
            ],
            bodyStr,
            15_000
        )
        let data = Data(wire.body.utf8)
        if (200..<300).contains(wire.status),
           let resp = try? JSONDecoder().decode(SelfRegisterHostResp.self, from: data) {
            boundHostID = resp.host_id
            currentHostQuotaState = resp.quota_state ?? "active"
            if let maxH = resp.max_bound_hosts, maxH > 0 { maxBoundHosts = maxH }
            if let activeC = resp.active_count { activeHostCount = max(0, activeC) }
            lastSelfRegisteredFingerprint = fingerprint
            pendingHostQuotaExceeded = nil
            dismissedHostQuotaPrompt = false
            onCloudAuthContextUpdated?(config.cloudURL, accessToken)
            ensureHostRelayLeaseLoopIfEligible()
        } else if wire.status == 409,
                  let conflict = try? JSONDecoder().decode(QuotaExceededResp.self, from: data),
                  (conflict.code == "host_quota_exceeded" || conflict.error == "host_quota_exceeded") {
            let maxH = max(1, conflict.max_bound_hosts ?? conflict.limit ?? effectiveMaxBoundHosts)
            maxBoundHosts = maxH
            if let activeC = conflict.active_count { activeHostCount = max(0, activeC) }
            pendingHostQuotaExceeded = HostQuotaExceededInfo(
                maxBoundHosts: maxH,
                activeCount: conflict.active_count ?? (conflict.active_hosts?.count ?? maxH),
                planID: conflict.plan_id ?? currentPlan.rawValue,
                activeHosts: conflict.active_hosts ?? []
            )
        }
    }

    public func replaceAndBindCurrentHost(replacingHostID: String) async -> Bool {
        let clean = replacingHostID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return false }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        dismissedHostQuotaPrompt = false
        await ensureHostSelfRegistered(force: true, replaceHostID: clean)
        await refreshDevicesAndHostsSilently()
        if pendingHostQuotaExceeded == nil && !boundHostID.isEmpty {
            statusMessage = "已替换并绑定本机到云端账号"
            return true
        }
        return false
    }

    public func dismissHostQuotaExceededPrompt() {
        pendingHostQuotaExceeded = nil
        dismissedHostQuotaPrompt = true
    }

    public func unbindHost(hostID: String) async -> Bool {
        let clean = hostID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isFeatureEnabled, isAuthenticated, !clean.isEmpty,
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
                authenticated: true
            )
            if boundHostID == clean {
                boundHostID = ""
                lastSelfRegisteredFingerprint = ""
                currentHostQuotaState = "active"
                ensureHostRelayLeaseLoopIfEligible()
            }
            dismissedHostQuotaPrompt = false
            await refreshDevicesAndHostsSilently()
            statusMessage = "已解绑该电脑并释放配额"
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    public func activateHost(hostID: String) async -> Bool {
        let clean = hostID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isFeatureEnabled, isAuthenticated, !clean.isEmpty,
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
                authenticated: true
            )
            await refreshDevicesAndHostsSilently()
            ensureHostRelayLeaseLoopIfEligible()
            statusMessage = "已设为当前生效设备"
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    private func fetchMeSilently() async {
        struct MeResp: Decodable {
            let account_id: String
            let masked_email: String
            let current_device_id: String?
        }
        guard let me: MeResp = try? await requestJSON(method: "GET", path: "/v1/me", authenticated: true) else {
            return
        }
        if let devID = me.current_device_id, !devID.isEmpty {
            cloudDeviceID = devID
            UserDefaults.standard.set(devID, forKey: cloudDeviceIDKey)
        }
        let updated = CloudUserProfile(
            id: me.account_id,
            displayName: me.masked_email,
            identifier: me.masked_email
        )
        user = updated
        persistSession(token: accessToken, user: updated)
    }

    private func fetchLiveEntitlementsSilently() async {
        guard let snap: LiveTallyEntitlementSnapshot = try? await requestJSON(
            method: "GET",
            path: "/v1/products/tally/entitlements",
            authenticated: true
        ) else { return }
        applyLiveEntitlementSnapshot(snap)
    }

    public func refreshDevices() async {
        await refreshDevicesAndHostsSilently()
    }

    private func refreshDevicesAndHostsSilently() async {
        struct DevicesResp: Decodable {
            let devices: [LiveDeviceDTO]
        }
        struct LiveDeviceDTO: Decodable {
            let device_id: String
            let client_id: String?
            let platform: String
            let device_name: String
            let is_current: Bool?
        }
        struct SeatsDTO: Decodable {
            let used: Int?
            let limit: Int?
        }
        struct HostsResp: Decodable {
            let hosts: [LiveBoundHostDTO]
            let seats: SeatsDTO?
            let max_bound_hosts: Int?
            let active_count: Int?
        }
        struct LiveHostHintsDTO: Decodable {
            let direct_addrs: [String]?
            let tailscale_ip: String?
            let device_code: String?
        }
        struct LiveBoundHostDTO: Decodable {
            let host_id: String
            let host_device_id: String
            let platform: String
            let display_name: String
            let status: String
            let quota_state: String?
            let endpoint_id: String
            let online: Bool?
            let connection_hints: LiveHostHintsDTO?
        }

        var items: [CloudDeviceItem] = []
        if let resp: DevicesResp = try? await requestJSON(method: "GET", path: "/v1/devices", authenticated: true) {
            items = resp.devices.map { d in
                let isHost = ["macos", "windows"].contains(d.platform.lowercased())
                return CloudDeviceItem(
                    deviceID: d.device_id,
                    hostID: "",
                    endpointID: "",
                    deviceCode: "",
                    deviceName: d.device_name,
                    platform: d.platform,
                    deviceRole: isHost ? "host" : "mobile",
                    online: d.is_current == true
                )
            }
        }
        if let hostsResp: HostsResp = try? await requestJSON(method: "GET", path: "/v1/products/tally/hosts", authenticated: true) {
            let resolvedMax = max(1, hostsResp.max_bound_hosts ?? hostsResp.seats?.limit ?? entitlementPayload.limits.maxSyncedHosts)
            maxBoundHosts = resolvedMax
            let computedActive = hostsResp.hosts.filter { ($0.quota_state ?? ($0.status == "suspended" ? "frozen_over_quota" : "active")) != "frozen_over_quota" }.count
            activeHostCount = max(0, hostsResp.active_count ?? hostsResp.seats?.used ?? computedActive)

            let myEndpoint = deviceRegistrationProvider?().endpointID ?? ""
            if let mine = hostsResp.hosts.first(where: {
                $0.host_device_id == cloudDeviceID || (!myEndpoint.isEmpty && $0.endpoint_id == myEndpoint)
            }) {
                boundHostID = mine.host_id
                currentHostQuotaState = mine.quota_state ?? (mine.status == "suspended" ? "frozen_over_quota" : "active")
            } else {
                boundHostID = ""
                currentHostQuotaState = "active"
            }
            for h in hostsResp.hosts {
                let qState = h.quota_state ?? (h.status == "suspended" ? "frozen_over_quota" : "active")
                let hostItem = CloudDeviceItem(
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
                if let idx = items.firstIndex(where: { $0.deviceID == h.host_device_id }) {
                    items[idx] = hostItem
                } else {
                    items.insert(hostItem, at: 0)
                }
            }
        }
        syncedDevices = items
    }

    public func createHostBindingCode() async -> String? {
        guard isFeatureEnabled, isAuthenticated,
              let reg = deviceRegistrationProvider?(),
              reg.endpointID.count == 64
        else { return nil }

        struct Hints: Encodable {
            let direct_addrs: [String]
            let tailscale_ip: String?
            let device_code: String?
        }
        struct Req: Encodable {
            let network_mode: String
            let endpoint_id: String
            let host_auth_version: Int
            let connection_hints: Hints
        }
        struct Resp: Decodable {
            let binding_code: String
            let expires_at: String?
            let ttl_seconds: Int?
        }

        let addrs = reg.lanHint.isEmpty ? [] : [reg.lanHint]
        let ts = reg.tailscaleIP.isEmpty ? nil : reg.tailscaleIP
        let code = reg.deviceCode.isEmpty ? nil : reg.deviceCode
        if let resp: Resp = try? await requestJSON(
            method: "POST",
            path: "/v1/products/tally/hosts/binding-codes",
            body: Req(
                network_mode: "tally",
                endpoint_id: reg.endpointID,
                host_auth_version: 1,
                connection_hints: Hints(direct_addrs: addrs, tailscale_ip: ts, device_code: code)
            ),
            authenticated: true
        ) {
            latestBindingCode = resp.binding_code
            return resp.binding_code
        }
        return nil
    }

    private func sendBoundHostHeartbeatIfBound() async {
        guard enableHostSync, !boundHostID.isEmpty,
              (isHostRunningProvider?() ?? true),
              let reg = deviceRegistrationProvider?(),
              reg.endpointID.count == 64
        else { return }
        struct Hints: Encodable {
            let direct_addrs: [String]
            let tailscale_ip: String?
            let device_code: String?
        }
        struct Req: Encodable {
            let endpoint_id: String
            let preferred_network: String
            let host_auth_version: Int
            let connection_hints: Hints
        }
        struct EmptyResp: Decodable {}
        let addrs = reg.lanHint.isEmpty ? [] : [reg.lanHint]
        let ts = reg.tailscaleIP.isEmpty ? nil : reg.tailscaleIP
        let code = reg.deviceCode.isEmpty ? nil : reg.deviceCode
        let _: EmptyResp? = try? await requestJSON(
            method: "POST",
            path: "/v1/products/tally/hosts/\(boundHostID)/heartbeat",
            body: Req(
                endpoint_id: reg.endpointID,
                preferred_network: "tally",
                host_auth_version: 1,
                connection_hints: Hints(direct_addrs: addrs, tailscale_ip: ts, device_code: code)
            ),
            authenticated: true
        )
    }

    public func notifyHostRunningStateChanged() {
        ensureHostRelayLeaseLoopIfEligible()
        guard enableHostSync, isAuthenticated, !boundHostID.isEmpty else { return }
        if isHostRunningProvider?() ?? true {
            Task { [weak self] in
                await self?.sendBoundHostHeartbeatIfBound()
            }
        } else {
            Task { [weak self] in
                await self?.notifyHostOfflineNow()
            }
        }
    }

    /// Best-effort synchronous-friendly notification to Tally Cloud that this host is going offline
    /// (app quit, system sleep, or remote service stopped) so Cloud clears online status & relay leases immediately.
    public func notifyHostOfflineNow() async {
        guard enableHostSync, isAuthenticated, !boundHostID.isEmpty else { return }
        struct EmptyResp: Decodable {}
        struct EmptyBody: Encodable {}
        let _: EmptyResp? = try? await requestJSON(
            method: "POST",
            path: "/v1/products/tally/hosts/\(boundHostID)/offline",
            body: EmptyBody(),
            authenticated: true
        )
    }

    public func ensureHostRelayLeaseLoopIfEligible() {
        guard enableHostSync else { return }
        let hostRunning = isHostRunningProvider?() ?? true
        let canRelay = hostRunning && entitlementPayload.features.proRelay && !boundHostID.isEmpty
        if !canRelay {
            relayLeaseTask?.cancel()
            relayLeaseTask = nil
            currentRelayTicket = ""
            if relayToken != nil {
                relayToken = nil
                onRelayTokenUpdated?(nil)
            }
            return
        }
        if relayLeaseTask != nil { return }
        relayLeaseTask = Task { [weak self] in
            while let self, !Task.isCancelled, self.isAuthenticated,
                  (self.isHostRunningProvider?() ?? true),
                  self.entitlementPayload.features.proRelay {
                await self.leaseOrRenewHostRelayOnce()
                try? await Task.sleep(for: .seconds(35))
            }
            self?.relayLeaseTask = nil
        }
    }

    private func leaseOrRenewHostRelayOnce() async {
        guard let reg = deviceRegistrationProvider?(),
              reg.endpointID.count == 64,
              !boundHostID.isEmpty
        else { return }

        struct LeaseReq: Encodable {
            let endpoint: String
            let host: String
            let host_id: String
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

        let ticketToRenew = currentRelayTicket.isEmpty ? nil : currentRelayTicket
        var resp: LeaseResp? = try? await requestJSON(
            method: "POST",
            path: "/v1/products/tally/relay/lease",
            body: LeaseReq(endpoint: reg.endpointID, host: reg.endpointID, host_id: boundHostID, ticket: ticketToRenew),
            authenticated: true
        )
        if resp == nil && ticketToRenew != nil {
            currentRelayTicket = ""
            resp = try? await requestJSON(
                method: "POST",
                path: "/v1/products/tally/relay/lease",
                body: LeaseReq(endpoint: reg.endpointID, host: reg.endpointID, host_id: boundHostID, ticket: nil),
                authenticated: true
            )
        }
        guard let lease = resp else { return }
        let leasedRelay = lease.relay_url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !leasedRelay.isEmpty else { return }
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
        let changed = (lease.ticket != currentRelayTicket)
            || (relayToken?.relayURL != leasedRelay)
            || (relayToken?.relayURLs != leasedPool)
            || (relayToken?.udpRelayEnabled != udpEnabled)
            || (relayToken?.udpRelayPort != udpPort)
        currentRelayTicket = lease.ticket
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let token = RelayTokenResponse(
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
    }

    public func claimFreeTrial() async throws -> Bool {
        guard isFeatureEnabled, isAuthenticated else { return false }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        struct TrialReq: Encodable { let offer_id: String }
        struct TrialResp: Decodable { let trial_id: String? }
        let _: TrialResp = try await requestJSON(
            method: "POST",
            path: "/v1/products/tally/trials",
            body: TrialReq(offer_id: "trial"),
            authenticated: true
        )
        trialAvailable = false
        await syncAccountStateSilently()
        return isPro
    }

    public func submitOfflineInboxAlert(
        eventRef: String,
        sessionID: String,
        hostName: String,
        agentName: String,
        projectName: String,
        phase: String,
        title: String,
        body: String,
        occurredAtMs: Int64
    ) async {
        guard isFeatureEnabled, isAuthenticated, enableHostSync else { return }
        struct InboxAlertReq: Encodable {
            let event_ref: String
            let session_id: String
            let host_name: String
            let agent_name: String
            let project_name: String
            let phase: String
            let title: String
            let body: String
            let occurred_at_ms: Int64
        }
        struct InboxAlertResp: Decodable { let deduplicated: Bool? }
        let cleanPhase = ["needs_attention", "failed", "completed"].contains(phase) ? phase : "completed"
        let _: InboxAlertResp? = try? await requestJSON(
            method: "POST",
            path: "/v1/tally/inbox-alerts",
            body: InboxAlertReq(
                event_ref: String(eventRef.prefix(96)),
                session_id: String(sessionID.prefix(128)),
                host_name: String(hostName.prefix(96)),
                agent_name: String(agentName.prefix(64)),
                project_name: String(projectName.prefix(96)),
                phase: cleanPhase,
                title: String(title.prefix(160)),
                body: String(body.prefix(400)),
                occurred_at_ms: occurredAtMs
            ),
            authenticated: true
        )
    }

    public func removeDevice(deviceID: String) async {
        guard isFeatureEnabled, isAuthenticated,
              let encoded = deviceID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
        else { return }
        struct EmptyResp: Decodable {}
        let _: EmptyResp? = try? await requestJSON(method: "DELETE", path: "/v1/devices/\(encoded)", authenticated: true)
        syncedDevices.removeAll { $0.deviceID == deviceID }
    }

    public func logout() async {
        cancelQRLoginSession()
        relayLeaseTask?.cancel()
        relayLeaseTask = nil
        if isFeatureEnabled && !accessToken.isEmpty {
            struct EmptyResp: Decodable {}
            let _: EmptyResp? = try? await requestJSON(method: "POST", path: "/v1/auth/logout", authenticated: true)
        }
        clearLocalSession()
    }

    // MARK: - Live Entitlement Snapshot Mapping & Persistence

    private struct LiveTallyEntitlementSnapshot: Codable {
        let product_id: String
        let plan_id: String
        let status: String
        let revision: Int?
        let server_time: String?
        let expires_at: String?
        let trial_available: Bool?
        let capabilities: [String: Bool]?
        let quotas: [String: Int]?
        let network: CloudNetworkConfig?
    }

    private func applyLiveEntitlementSnapshot(_ snap: LiveTallyEntitlementSnapshot) {
        let isProPlan = snap.plan_id.lowercased() == "pro" && ["active", "trialing"].contains(snap.status.lowercased())
        trialAvailable = snap.trial_available ?? false
        let hostedRelay = snap.capabilities?["hosted_relay"] ?? isProPlan
        let hostedAlerts = snap.capabilities?["hosted_alerts"] ?? isProPlan
        let highFPS = snap.capabilities?["high_fps"] ?? true
        let highFPSLimitedFree = snap.capabilities?["high_fps_limited_free"] ?? false
        let maxHosts = snap.quotas?["max_bound_hosts"] ?? (isProPlan ? 4 : 1)
        maxBoundHosts = max(1, maxHosts)
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let periodEndMs = Self.parseISO8601Ms(snap.expires_at) ?? 0
        planExpiresAtText = Self.formatExpiryDate(snap.expires_at)

        let payload = EntitlementPayload(
            schemaVersion: 1,
            userID: user?.id ?? "",
            plan: isProPlan ? .pro : .free,
            planStatus: snap.status,
            periodEndMs: periodEndMs,
            issuedAtMs: nowMs,
            expiresAtMs: nowMs + 86_400_000,
            graceUntilMs: nowMs + 3 * 86_400_000,
            features: EntitlementFeatures(
                managedAI: true,
                managedSTT: true,
                proRelay: hostedRelay,
                accountDeviceSync: true,
                cloudBlindPush: hostedAlerts,
                mobileTeleprompter: true,
                highFPS: highFPS,
                highFPSLimitedFree: highFPSLimitedFree
            ),
            limits: EntitlementLimits(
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
            usage: EntitlementUsage(
                aiCreditsUsed: 0,
                aiCreditsTotal: isProPlan ? 1000 : 30,
                sttMinutesUsed: 0,
                sttMinutesTotal: isProPlan ? 600 : 30,
                remoteCommandsToday: 0,
                syncedDevicesCount: max(1, syncedDevices.count)
            )
        )
        evaluation = .active(payload)
        if let network = snap.network {
            latestNetworkConfig = network
            onCloudNetworkConfigUpdated?(network)
        }
        if let data = try? JSONEncoder().encode(snap) {
            UserDefaults.standard.set(data, forKey: cachedEntitlementKey)
        }
    }

    private func persistSession(token: String, user: CloudUserProfile) {
        _ = secretStore.saveSecret(token, account: KeychainSecretStore.cloudAccessTokenAccount)
        if let userData = try? JSONEncoder().encode(user),
           let userStr = String(data: userData, encoding: .utf8) {
            _ = secretStore.saveSecret(userStr, account: KeychainSecretStore.cloudUserProfileAccount)
        }
    }

    private func restorePersistedSession() {
        guard isFeatureEnabled else { return }
        accessToken = secretStore.readSecret(account: KeychainSecretStore.cloudAccessTokenAccount)
        let userRaw = secretStore.readSecret(account: KeychainSecretStore.cloudUserProfileAccount)
        if let data = userRaw.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(CloudUserProfile.self, from: data) {
            user = decoded
        }
        if let cached = UserDefaults.standard.data(forKey: cachedEntitlementKey),
           let snap = try? JSONDecoder().decode(LiveTallyEntitlementSnapshot.self, from: cached) {
            applyLiveEntitlementSnapshot(snap)
        }
    }

    private func clearLocalSession() {
        accessToken = ""
        refreshToken = ""
        cloudDeviceID = ""
        boundHostID = ""
        latestBindingCode = ""
        currentRelayTicket = ""
        lastSelfRegisteredFingerprint = ""
        planExpiresAtText = ""
        user = nil
        signedEnvelope = nil
        evaluation = nil
        relayToken = nil
        latestNetworkConfig = nil
        syncedDevices = []
        maxBoundHosts = 1
        activeHostCount = 0
        currentHostQuotaState = "active"
        pendingHostQuotaExceeded = nil
        dismissedHostQuotaPrompt = false
        redeemHistory = []
        statusMessage = ""
        errorMessage = nil
        UserDefaults.standard.removeObject(forKey: cloudDeviceIDKey)
        UserDefaults.standard.removeObject(forKey: cachedEntitlementKey)
        _ = secretStore.deleteSecret(account: KeychainSecretStore.cloudAccessTokenAccount)
        _ = secretStore.deleteSecret(account: KeychainSecretStore.cloudRefreshTokenAccount)
        _ = secretStore.deleteSecret(account: KeychainSecretStore.cloudEntitlementEnvelopeAccount)
        _ = secretStore.deleteSecret(account: KeychainSecretStore.cloudUserProfileAccount)
        onCloudAuthContextUpdated?("", "")
        onCloudSessionCleared?()
        onRelayTokenUpdated?(nil)
    }

    // MARK: - Pinned HTTPS Transport via Rust openuu_cloud_http_request_json

    private struct EmptyBody: Encodable {}

    private func requestJSON<R: Decodable>(
        method: String,
        path: String,
        extraHeaders: [String: String] = [:],
        authenticated: Bool
    ) async throws -> R {
        try await requestJSON(
            method: method,
            path: path,
            body: Optional<EmptyBody>.none,
            extraHeaders: extraHeaders,
            authenticated: authenticated
        )
    }

    private func requestJSON<B: Encodable, R: Decodable>(
        method: String,
        path: String,
        body: B?,
        extraHeaders: [String: String] = [:],
        authenticated: Bool
    ) async throws -> R {
        guard isFeatureEnabled else { throw CloudAccountError.cloudNotConfigured }
        var headers = extraHeaders
        if authenticated {
            guard !accessToken.isEmpty else { throw CloudAccountError.unauthenticated }
            headers["Authorization"] = "Bearer \(accessToken)"
        }
        var bodyString: String? = nil
        if let body {
            headers["Content-Type"] = "application/json"
            let data = try JSONEncoder().encode(body)
            bodyString = String(data: data, encoding: .utf8)
        }
        let wire = await httpRequestHandler(
            method,
            config.cloudURL + path,
            headers,
            bodyString,
            15_000
        )
        if wire.status == 0 {
            throw CloudAccountError.serverError(0, "连接云端失败：\(wire.error)")
        }
        let data = Data(wire.body.utf8)
        return try decodeResponse(code: wire.status, data: data)
    }

    private struct APIErrorBody: Decodable {
        let error: String?
        let code: String?
        let message: String?
        let detail: String?
    }

    private func decodeResponse<R: Decodable>(code: Int, data: Data) throws -> R {
        guard (200..<300).contains(code) else {
            let parsed = try? JSONDecoder().decode(APIErrorBody.self, from: data)
            let rawCode = parsed?.code ?? parsed?.error ?? ""
            let msg = Self.localizedCloudError(code: rawCode, fallback: parsed?.message ?? parsed?.detail, status: code)
            if code == 401 {
                throw CloudAccountError.unauthenticated
            }
            if code == 402 {
                throw CloudAccountError.quotaExhausted(msg)
            }
            throw CloudAccountError.serverError(code, msg)
        }
        if R.self == EmptyDecodePlaceholder.self {
            return EmptyDecodePlaceholder() as! R
        }
        guard let decoded = try? JSONDecoder().decode(R.self, from: data) else {
            if let empty = try? JSONDecoder().decode(R.self, from: Data("{}".utf8)) {
                return empty
            }
            throw CloudAccountError.invalidResponse
        }
        return decoded
    }

    private struct EmptyDecodePlaceholder: Decodable {}

    private static func localizedCloudError(code: String, fallback: String?, status: Int) -> String {
        switch code {
        case "invalid_credentials": return "用户名或密码错误"
        case "username_taken": return "该用户名已被注册，请直接登录或更换用户名"
        case "invalid_password": return "密码不符合安全要求（需 6-18 位且不能与用户名相同）"
        case "validation_error": return "用户名需 4-32 位字母/数字/下划线，密码需 6-18 位"
        case "redemption_code_invalid": return "卡密格式无效或不存在"
        case "redemption_code_used": return "该卡密已被兑换"
        case "redemption_code_expired": return "该卡密已过期"
        case "redemption_code_revoked": return "该卡密已被吊销"
        case "too_many_attempts", "rate_limited": return "尝试过于频繁，请稍后再试"
        case "account_closed": return "该账号已注销"
        case "capability_required": return "当前账号为 Free，升级 Pro 后即可启用托管高速中继"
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
