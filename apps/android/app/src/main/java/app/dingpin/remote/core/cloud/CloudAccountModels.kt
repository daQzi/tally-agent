package app.dingpin.remote.core.cloud

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

@Serializable
data class CloudConfig(
    @SerialName("cloud_url") val cloudUrl: String = "",
    @SerialName("cloud_entitlement_pubkey") val entitlementPubkeyB64: String = ""
) {
    val normalizedUrl: String get() = cloudUrl.trim().trimEnd('/')
    val isEnabled: Boolean get() = normalizedUrl.isNotEmpty()
}

@Serializable
data class CloudUserProfile(
    val id: String = "",
    @SerialName("display_name") val displayName: String = "",
    val identifier: String = "",
    val email: String = "",
    val phone: String = ""
)

@Serializable
data class SignedEntitlementEnvelope(
    @SerialName("payload_b64") val payloadB64: String = "",
    @SerialName("signature_b64") val signatureB64: String = "",
    @SerialName("key_id") val keyId: String = "k1"
)

@Serializable
data class EntitlementFeatures(
    @SerialName("managed_ai") val managedAi: Boolean = true,
    @SerialName("managed_stt") val managedStt: Boolean = true,
    @SerialName("pro_relay") val proRelay: Boolean = false,
    @SerialName("account_device_sync") val accountDeviceSync: Boolean = true,
    @SerialName("cloud_blind_push") val cloudBlindPush: Boolean = true,
    @SerialName("mobile_teleprompter") val mobileTeleprompter: Boolean = true,
    @SerialName("high_fps") val highFps: Boolean = true,
    @SerialName("high_fps_limited_free") val highFpsLimitedFree: Boolean = false
)

@Serializable
data class EntitlementLimits(
    @SerialName("max_synced_hosts") val maxSyncedHosts: Int = 1,
    @SerialName("max_synced_mobiles") val maxSyncedMobiles: Int = 1,
    @SerialName("relay_profile") val relayProfile: String = "economy",
    @SerialName("relay_max_bitrate_bps") val relayMaxBitrateBps: Int = 1_500_000,
    @SerialName("relay_max_fps") val relayMaxFps: Int = 20,
    @SerialName("relay_max_long_edge") val relayMaxLongEdge: Int = 1600,
    @SerialName("daily_remote_commands") val dailyRemoteCommands: Int = 20,
    @SerialName("daily_push_limit") val dailyPushLimit: Int = 30,
    @SerialName("teleprompter_free_minutes") val teleprompterFreeMinutes: Int = 5
)

@Serializable
data class EntitlementUsage(
    @SerialName("ai_credits_used") val aiCreditsUsed: Int = 0,
    @SerialName("ai_credits_total") val aiCreditsTotal: Int = 30,
    @SerialName("stt_minutes_used") val sttMinutesUsed: Int = 0,
    @SerialName("stt_minutes_total") val sttMinutesTotal: Int = 30,
    @SerialName("remote_commands_today") val remoteCommandsToday: Int = 0,
    @SerialName("synced_devices_count") val syncedDevicesCount: Int = 1
)

@Serializable
data class EntitlementPayload(
    @SerialName("schema_version") val schemaVersion: Int = 1,
    @SerialName("user_id") val userId: String = "",
    val plan: String = "free",
    @SerialName("plan_status") val planStatus: String = "active",
    @SerialName("period_end_ms") val periodEndMs: Long = 0L,
    @SerialName("issued_at_ms") val issuedAtMs: Long = 0L,
    @SerialName("expires_at_ms") val expiresAtMs: Long = 0L,
    @SerialName("grace_until_ms") val graceUntilMs: Long = 0L,
    val features: EntitlementFeatures = EntitlementFeatures(),
    val limits: EntitlementLimits = EntitlementLimits(),
    val usage: EntitlementUsage = EntitlementUsage()
) {
    val isPro: Boolean
        get() = plan.equals("pro", ignoreCase = true) &&
            (planStatus.equals("active", ignoreCase = true) || planStatus.equals("trialing", ignoreCase = true))
    val badgeLabel: String get() = if (isPro) "PRO" else "FREE"

    companion object {
        fun freeFallback(userId: String = ""): EntitlementPayload {
            val now = System.currentTimeMillis()
            return EntitlementPayload(
                userId = userId,
                plan = "free",
                planStatus = "active",
                issuedAtMs = now,
                expiresAtMs = now + 86_400_000L,
                graceUntilMs = now + 3L * 86_400_000L
            )
        }
    }
}

@Serializable
data class RelayTokenResponse(
    @SerialName("coord_url") val coordUrl: String = "",
    @SerialName("relay_url") val relayUrl: String = "",
    @SerialName("relay_urls") val relayUrls: List<String> = emptyList(),
    @SerialName("relay_auth_token") val relayAuthToken: String = "",
    @SerialName("relay_profile") val relayProfile: String = "economy",
    @SerialName("push_quota_token") val pushQuotaToken: String = "",
    @SerialName("expires_at_ms") val expiresAtMs: Long = 0L,
    @SerialName("udp_relay_enabled") val udpRelayEnabled: Boolean = true,
    @SerialName("udp_relay_port") val udpRelayPort: Int = 7842
)

@Serializable
data class CloudDeviceItem(
    @SerialName("device_id") val deviceId: String = "",
    @SerialName("host_id") val hostId: String = "",
    @SerialName("endpoint_id") val endpointId: String = "",
    @SerialName("device_code") val deviceCode: String = "",
    @SerialName("device_name") val deviceName: String = "",
    val platform: String = "",
    @SerialName("device_role") val deviceRole: String = "",
    @SerialName("lan_hint") val lanHint: String = "",
    @SerialName("tailscale_ip") val tailscaleIp: String = "",
    val online: Boolean = false,
    @SerialName("quota_state") val quotaState: String = "active",
    @SerialName("last_seen_ms") val lastSeenMs: Long = 0L
) {
    val isFrozenOverQuota: Boolean get() = quotaState.equals("frozen_over_quota", ignoreCase = true)
}

@Serializable
data class CloudAuthSessionResponse(
    @SerialName("access_token") val accessToken: String = "",
    @SerialName("expires_in") val expiresIn: Int = 900,
    @SerialName("refresh_token") val refreshToken: String = "",
    val user: CloudUserProfile = CloudUserProfile(),
    val entitlement: SignedEntitlementEnvelope = SignedEntitlementEnvelope(),
    @SerialName("relay_token") val relayToken: RelayTokenResponse? = null
)

@Serializable
data class RedeemCodeResponse(
    val ok: Boolean = false,
    val code: String = "",
    @SerialName("reward_kind") val rewardKind: String = "pro_duration",
    @SerialName("reward_label") val rewardLabel: String = "",
    @SerialName("added_days") val addedDays: Int = 0,
    @SerialName("added_ai_credits") val addedAiCredits: Int = 0,
    @SerialName("added_stt_minutes") val addedSttMinutes: Int = 0,
    val entitlement: SignedEntitlementEnvelope = SignedEntitlementEnvelope(),
    @SerialName("relay_token") val relayToken: RelayTokenResponse? = null
)

@Serializable
data class MobileAgentHookSession(
    @SerialName("session_id") val sessionId: String = "",
    val agent: String = "agent",
    @SerialName("agent_name") val agentName: String = "",
    @SerialName("project_name") val projectName: String = "",
    @SerialName("session_title") val sessionTitle: String = "",
    val cwd: String = "",
    val phase: String = "running",
    val headline: String = "",
    val detail: String = "",
    @SerialName("markdown_body") val markdownBody: String = "",
    @SerialName("updated_at_ms") val updatedAtMs: Long = 0L,
    @SerialName("matched_window_id") val matchedWindowId: Long? = null,
    @SerialName("matched_bundle_id") val matchedBundleId: String = ""
) {
    val displayAgentName: String get() = agentName.ifBlank { agent }
    val fullReplyMarkdown: String get() = markdownBody.trim().ifEmpty { detail.trim() }
    val needsAttention: Boolean
        get() = phase.lowercase() in setOf(
            "needs_attention",
            "failed",
            "waiting_approval",
            "waiting_input",
            "error",
            "blocked"
        )
    val isWorking: Boolean
        get() = phase.lowercase() in setOf("working", "running", "busy")
}

@Serializable
data class MobileAgentHooksFeedPayload(
    val sessions: List<MobileAgentHookSession> = emptyList()
)

@Serializable
data class MobileLiveQATeleprompterEvent(
    val mode: String = "live_qa",
    val active: Boolean = false,
    val question: String = "",
    @SerialName("answer_markdown") val answerMarkdown: String = "",
    @SerialName("is_streaming") val isStreaming: Boolean = false,
    @SerialName("cited_sources") val citedSources: List<String> = emptyList(),
    @SerialName("elapsed_seconds") val elapsedSeconds: Int = 0,
    @SerialName("updated_at_ms") val updatedAtMs: Long = 0L
)

@Serializable
data class CloudOfferItem(
    @SerialName("offer_id") val offerId: String = "",
    @SerialName("plan_id") val planId: String = "pro",
    val title: String = "",
    val subtitle: String = "",
    val badge: String = "",
    val recommended: Boolean = false,
    val currency: String = "CNY",
    @SerialName("amount_minor") val amountMinor: Int = 0,
    @SerialName("original_amount_minor") val originalAmountMinor: Int? = null,
    @SerialName("duration_days") val durationDays: Int = 30,
    val channel: String = "",
    @SerialName("payment_methods") val paymentMethods: List<String> = emptyList(),
    val purchasable: Boolean = true
) {
    val isEpay: Boolean get() = channel.equals("epay", ignoreCase = true) && amountMinor > 0 && purchasable
    val displayPriceYuan: String
        get() {
            val yuan = amountMinor / 100
            val fen = amountMinor % 100
            return if (fen == 0) "¥$yuan" else "¥$yuan.${fen.toString().padStart(2, '0')}"
        }
    val displayOriginalYuan: String?
        get() {
            val orig = originalAmountMinor?.takeIf { it > amountMinor } ?: return null
            val yuan = orig / 100
            val fen = orig % 100
            return if (fen == 0) "¥$yuan" else "¥$yuan.${fen.toString().padStart(2, '0')}"
        }
}

@Serializable
data class CloudOrderResponse(
    @SerialName("order_id") val orderId: String = "",
    @SerialName("offer_id") val offerId: String = "",
    @SerialName("plan_id") val planId: String = "pro",
    val channel: String = "",
    @SerialName("payment_method") val paymentMethod: String = "",
    val currency: String = "CNY",
    @SerialName("amount_minor") val amountMinor: Int = 0,
    @SerialName("duration_days") val durationDays: Int = 30,
    val status: String = "pending_payment",
    @SerialName("checkout_url") val checkoutUrl: String = "",
    @SerialName("qr_code_url") val qrCodeUrl: String? = null
) {
    val isPaid: Boolean get() = status.equals("paid", ignoreCase = true)
}

data class CloudInboxAlertItem(
    val id: String = "",
    val hostDeviceId: String = "",
    val hostName: String = "",
    val eventRef: String = "",
    val sessionId: String = "",
    val agentName: String = "",
    val projectName: String = "",
    val phase: String = "completed",
    val title: String = "",
    val body: String = "",
    val occurredAtMs: Long = 0L,
    val read: Boolean = false
)

data class CloudUiState(
    val config: CloudConfig = CloudConfig(),
    val user: CloudUserProfile? = null,
    val entitlement: EntitlementPayload = EntitlementPayload.freeFallback(),
    val relayToken: RelayTokenResponse? = null,
    val syncedDevices: List<CloudDeviceItem> = emptyList(),
    val offers: List<CloudOfferItem> = emptyList(),
    val activeCheckoutOrder: CloudOrderResponse? = null,
    val maxBoundHosts: Int = 1,
    val activeHostCount: Int = 0,
    val planExpiresAtText: String = "",
    val trialAvailable: Boolean = false,
    val isBusy: Boolean = false,
    val errorMessage: String? = null,
    val statusMessage: String? = null,
    val otpCooldownSeconds: Int = 0
) {
    val isCloudEnabled: Boolean get() = config.isEnabled
    val isLoggedIn: Boolean get() = user != null
    val isPro: Boolean get() = entitlement.isPro
    val requiresLoginGate: Boolean get() = isCloudEnabled && !isLoggedIn
    val effectiveMaxBoundHosts: Int get() = maxOf(maxBoundHosts, entitlement.limits.maxSyncedHosts, 1)
    val epayOffers: List<CloudOfferItem> get() = offers.filter { it.isEpay }
    val hasOnlineCheckout: Boolean get() = epayOffers.isNotEmpty()
}

object RedeemCodeNormalizer {
    fun normalize(raw: String): String = raw.trim().replace(" ", "").uppercase()
}

data class BoundHostQuotaConflictItem(
    val hostId: String = "",
    val displayName: String = "",
    val platform: String = "",
    val deviceCode: String = "",
    val online: Boolean = false
)

data class BindHostQuotaConflict(
    val maxBoundHosts: Int = 1,
    val activeCount: Int = 1,
    val planId: String = "free",
    val activeHosts: List<BoundHostQuotaConflictItem> = emptyList()
)

sealed class BindHostResult {
    data object Bound : BindHostResult()
    data class QuotaExceeded(val conflict: BindHostQuotaConflict) : BindHostResult()
    data class Failed(val message: String) : BindHostResult()
}
