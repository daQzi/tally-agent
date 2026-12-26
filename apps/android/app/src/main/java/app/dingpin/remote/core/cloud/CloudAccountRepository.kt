package app.dingpin.remote.core.cloud

import android.content.Context
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import app.dingpin.remote.core.update.AppUpdater
import java.nio.charset.StandardCharsets
import java.security.KeyStore
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import org.json.JSONObject
import ren.onekb.openuu.CloudConnectFailure
import ren.onekb.openuu.ConnectionFailurePolicy
import ren.onekb.openuu.OpenUUNativeBridge

/**
 * Native Android client for Tally Cloud authentication and entitlements
 * routed through `OpenUUNativeBridge.cloudHttpRequestJsonSafe` (strict pinned TLS).
 */
class CloudAccountRepository(
    private val context: Context,
    private val scope: CoroutineScope
) {
    private val json = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
        coerceInputValues = true
    }
    private val prefs = context.getSharedPreferences("tally_cloud_session_v1", Context.MODE_PRIVATE)
    private var accessToken: String? = null
    private var cloudDeviceId: String = ""
    private var activeSessionId: String = ""
    private var activeRelayTicket: String = ""
    private var relayLeaseJob: Job? = null
    private var boundHosts: List<BoundHostRecord> = emptyList()

    private data class BoundHostRecord(
        val hostId: String,
        val hostDeviceId: String,
        val displayName: String,
        val platform: String,
        val endpointId: String,
        val deviceCode: String,
        val status: String,
        val quotaState: String,
        val online: Boolean,
        val tailscaleIp: String,
        val lanHint: String
    )

    data class CloudConnectAuth(
        val grantToken: String = "",
        val relayActive: Boolean = false,
        val failure: CloudConnectFailure = CloudConnectFailure.NONE,
        val failureDetail: String = ""
    )

    private val _state = MutableStateFlow(CloudUiState(config = loadCloudConfig()))
    val state: StateFlow<CloudUiState> = _state.asStateFlow()

    var deviceIdentityProvider: (() -> Pair<String, String>)? = null
    var onDevicesSynced: ((List<CloudDeviceItem>) -> Unit)? = null
    var onRelayTokenUpdated: ((RelayTokenResponse?) -> Unit)? = null
    var onNetworkConfigUpdated: ((coordUrl: String, directDomains: List<String>) -> Unit)? = null
    var onSessionCleared: (() -> Unit)? = null
    @Volatile var latestNetworkConfig: Pair<String, List<String>>? = null
        private set

    init {
        restoreCachedSession()
    }

    private fun loadCloudConfig(): CloudConfig {
        val raw = OpenUUNativeBridge.getCloudConfigJsonSafe()
        return runCatching { json.decodeFromString(CloudConfig.serializer(), raw) }
            .getOrDefault(CloudConfig())
    }

    private fun stableInstallationId(): String {
        val existing = prefs.getString("tally_cloud_installation_id", null)
        if (!existing.isNullOrBlank()) return existing
        val fresh = "android-${UUID.randomUUID().toString().lowercase()}"
        prefs.edit().putString("tally_cloud_installation_id", fresh).apply()
        return fresh
    }

    private fun deviceName(): String =
        "${Build.MANUFACTURER} ${Build.MODEL}".trim().ifBlank { "Tally Android" }

    fun bootstrap() {
        val st = _state.value
        if (!st.isCloudEnabled || !st.isLoggedIn) return
        scope.launch { refreshAll() }
    }

    // --- Auth (`tally-cloud:password-v3`) ---

    fun registerAsync(username: String, password: String) {
        scope.launch { registerWithPassword(username, password) }
    }

    fun loginAsync(username: String, password: String) {
        scope.launch { loginWithPassword(username, password) }
    }

    fun refreshAllAsync() {
        scope.launch { refreshAll() }
    }

    fun redeemCodeAsync(rawCode: String, onSuccess: () -> Unit = {}) {
        scope.launch {
            if (redeemCode(rawCode)) {
                onSuccess()
            }
        }
    }

    fun fetchOffersAsync() {
        scope.launch { fetchOffers() }
    }

    fun createEpayOrderAsync(
        offerId: String,
        paymentMethod: String,
        onCreated: (CloudOrderResponse) -> Unit = {}
    ) {
        scope.launch {
            val order = createEpayOrder(offerId, paymentMethod)
            if (order != null) {
                onCreated(order)
            }
        }
    }

    fun verifyActiveOrderAsync(orderId: String, onPaid: () -> Unit = {}) {
        scope.launch {
            if (verifyOrderPayment(orderId)) {
                onPaid()
            }
        }
    }

    fun clearActiveCheckoutOrder() {
        _state.update { it.copy(activeCheckoutOrder = null) }
    }

    fun logoutAsync(beforeLogout: () -> Unit = {}) {
        scope.launch {
            beforeLogout()
            logout()
        }
    }

    suspend fun registerWithPassword(username: String, password: String): Boolean =
        authenticate(path = "/v1/auth/register", username = username, password = password)

    suspend fun loginWithPassword(username: String, password: String): Boolean =
        authenticate(path = "/v1/auth/login", username = username, password = password)

    private suspend fun authenticate(path: String, username: String, password: String): Boolean {
        val cleanUser = username.trim()
        if (!Regex("^[A-Za-z0-9_]{4,32}$").matches(cleanUser)) {
            _state.update { it.copy(errorMessage = "用户名需为 4-32 位字母、数字或下划线") }
            return false
        }
        val isRegister = path.endsWith("/register")
        if (isRegister) {
            if (password.length !in 6..18) {
                _state.update { it.copy(errorMessage = "密码长度需为 6-18 位字符") }
                return false
            }
        } else {
            if (password.length < 6) {
                _state.update { it.copy(errorMessage = "密码长度至少 6 位字符") }
                return false
            }
        }
        _state.update { it.copy(isBusy = true, errorMessage = null, statusMessage = null) }
        return try {
            val body = JSONObject()
                .put("username", cleanUser)
                .put("password", password)
                .put("client_id", "tally.android")
                .put("installation_id", stableInstallationId())
                .put("device_name", deviceName())
                .put("app_version", AppUpdater.currentVersion())
                .toString()
            val (httpCode, resp, netErr) = cloudRequest("POST", path, body = body, authorized = false)
            if (httpCode in 200..299) {
                val obj = JSONObject(resp)
                val token = obj.optString("token", "")
                val accountId = obj.optString("account_id", "")
                val deviceId = obj.optString("device_id", "")
                if (token.isBlank()) {
                    _state.update { it.copy(isBusy = false, errorMessage = "云端未返回访问令牌") }
                    return false
                }
                accessToken = token
                cloudDeviceId = deviceId
                val profile = CloudUserProfile(
                    id = accountId,
                    displayName = cleanUser,
                    identifier = cleanUser
                )
                saveSecret("access_token", token)
                saveSecret("cloud_device_id", deviceId)
                saveSecret("user_profile", json.encodeToString(CloudUserProfile.serializer(), profile))
                _state.update { it.copy(user = profile, errorMessage = null) }
                refreshAll()
                _state.update { it.copy(isBusy = false) }
                true
            } else {
                _state.update { it.copy(isBusy = false, errorMessage = extractError(resp, httpCode, netErr)) }
                false
            }
        } catch (ce: CancellationException) {
            _state.update { it.copy(isBusy = false) }
            throw ce
        } catch (t: Throwable) {
            _state.update { it.copy(isBusy = false, errorMessage = t.message ?: "账号认证失败") }
            false
        }
    }

    // --- Pro Redeem Code (`POST /v1/products/tally/redemptions`) ---

    suspend fun redeemCode(rawCode: String): Boolean {
        val normalized = RedeemCodeNormalizer.normalize(rawCode)
        if (normalized.length < 10) {
            _state.update { it.copy(errorMessage = "请输入完整的兑换卡密（TALLY-PRO-...）") }
            return false
        }
        _state.update { it.copy(isBusy = true, errorMessage = null, statusMessage = null) }
        return try {
            val body = JSONObject().put("code", normalized).toString()
            val (httpCode, resp, netErr) = cloudRequest(
                method = "POST",
                path = "/v1/products/tally/redemptions",
                body = body,
                authorized = true,
                extraHeaders = mapOf("Idempotency-Key" to UUID.randomUUID().toString())
            )
            if (httpCode in 200..299) {
                applyLiveEntitlementJson(resp)
                val expires = _state.value.planExpiresAtText
                val label = if (expires.isNotBlank()) "已升级为 Pro 会员（有效期至 $expires）" else "已升级为 Pro 会员"
                _state.update { it.copy(isBusy = false, statusMessage = label, errorMessage = null) }
                true
            } else {
                _state.update { it.copy(isBusy = false, errorMessage = extractError(resp, httpCode, netErr)) }
                false
            }
        } catch (ce: CancellationException) {
            _state.update { it.copy(isBusy = false) }
            throw ce
        } catch (t: Throwable) {
            _state.update { it.copy(isBusy = false, errorMessage = t.message ?: "卡密兑换失败") }
            false
        }
    }

    suspend fun bindHostWithCode(
        bindingCode: String,
        displayName: String? = null,
        replaceHostId: String? = null
    ): BindHostResult {
        val clean = bindingCode.trim()
        if (!_state.value.isCloudEnabled || !_state.value.isLoggedIn || clean.isEmpty()) {
            return BindHostResult.Failed("云端账号未登录或绑定码无效")
        }
        val bodyObj = JSONObject().put("binding_code", clean)
        if (!displayName.isNullOrBlank()) {
            bodyObj.put("display_name", displayName.trim())
        }
        val cleanReplace = replaceHostId?.trim().orEmpty()
        if (cleanReplace.isNotEmpty()) {
            bodyObj.put("replace_host_id", cleanReplace)
        }
        val (httpCode, resp, netErr) = cloudRequest(
            method = "POST",
            path = "/v1/products/tally/hosts/bind",
            body = bodyObj.toString(),
            authorized = true,
            extraHeaders = mapOf("Idempotency-Key" to UUID.randomUUID().toString())
        )
        return when {
            httpCode in 200..299 -> {
                syncDevices()
                _state.update { it.copy(statusMessage = "已绑定电脑主机到云端账号", errorMessage = null) }
                BindHostResult.Bound
            }
            httpCode == 409 -> {
                val conflict = parseBindQuotaConflict(resp)
                if (conflict != null) {
                    _state.update { it.copy(errorMessage = null) }
                    BindHostResult.QuotaExceeded(conflict)
                } else {
                    val msg = extractError(resp, httpCode, netErr)
                    _state.update { it.copy(errorMessage = msg) }
                    BindHostResult.Failed(msg)
                }
            }
            else -> {
                val msg = extractError(resp, httpCode, netErr)
                _state.update { it.copy(errorMessage = msg) }
                BindHostResult.Failed(msg)
            }
        }
    }

    private fun parseBindQuotaConflict(resp: String): BindHostQuotaConflict? = runCatching {
        val obj = JSONObject(resp)
        val errCode = obj.optString("code", "").ifBlank { obj.optString("error", "") }
        if (errCode != "host_quota_exceeded") return@runCatching null
        val maxHosts = obj.optInt(
            "max_bound_hosts",
            obj.optInt("limit", _state.value.effectiveMaxBoundHosts)
        ).coerceAtLeast(1)
        val activeCount = obj.optInt("active_count", maxHosts).coerceAtLeast(0)
        val planId = obj.optString("plan_id", _state.value.entitlement.plan)
        val hostsArr = obj.optJSONArray("active_hosts")
        val items = buildList {
            if (hostsArr != null) {
                for (i in 0 until hostsArr.length()) {
                    val h = hostsArr.optJSONObject(i) ?: continue
                    val hints = h.optJSONObject("connection_hints")
                    val code = hints?.optString("device_code", "").orEmpty().takeUnless { it == "null" }.orEmpty()
                    add(
                        BoundHostQuotaConflictItem(
                            hostId = h.optString("host_id", ""),
                            displayName = h.optString("display_name", "Tally Host"),
                            platform = h.optString("platform", "macos"),
                            deviceCode = code,
                            online = h.optBoolean("online", false)
                        )
                    )
                }
            }
        }
        BindHostQuotaConflict(
            maxBoundHosts = maxHosts,
            activeCount = activeCount,
            planId = planId,
            activeHosts = items
        )
    }.getOrNull()

    suspend fun refreshAll() {
        if (!_state.value.isCloudEnabled || !_state.value.isLoggedIn) return
        fetchMe()
        fetchEntitlement()
        fetchOffers()
        syncDevices()
    }

    suspend fun fetchOffers() {
        if (!_state.value.isCloudEnabled) return
        val (code, resp, _) = cloudRequest("GET", "/v1/products/tally/offers?platform=android", authorized = false)
        if (code !in 200..299) return
        runCatching {
            val root = JSONObject(resp)
            val arr = root.optJSONArray("offers") ?: return
            val parsed = buildList {
                for (i in 0 until arr.length()) {
                    val o = arr.optJSONObject(i) ?: continue
                    val methodsArr = o.optJSONArray("payment_methods")
                    val methods = buildList {
                        if (methodsArr != null) {
                            for (m in 0 until methodsArr.length()) {
                                methodsArr.optString(m, "").takeIf { it.isNotBlank() }?.let { add(it) }
                            }
                        }
                    }
                    val orig = if (o.has("original_amount_minor") && !o.isNull("original_amount_minor")) {
                        o.optInt("original_amount_minor", 0).takeIf { it > 0 }
                    } else null
                    add(
                        CloudOfferItem(
                            offerId = o.optString("offer_id", ""),
                            planId = o.optString("plan_id", "pro"),
                            title = o.optString("title", ""),
                            subtitle = o.optString("subtitle", ""),
                            badge = o.optString("badge", ""),
                            recommended = o.optBoolean("recommended", false),
                            currency = o.optString("currency", "CNY"),
                            amountMinor = o.optInt("amount_minor", 0),
                            originalAmountMinor = orig,
                            durationDays = o.optInt("duration_days", 30),
                            channel = o.optString("channel", ""),
                            paymentMethods = methods,
                            purchasable = o.optBoolean("purchasable", true)
                        )
                    )
                }
            }
            _state.update { it.copy(offers = parsed) }
        }
    }

    suspend fun createEpayOrder(offerId: String, paymentMethod: String): CloudOrderResponse? {
        if (!_state.value.isCloudEnabled || !_state.value.isLoggedIn) return null
        _state.update { it.copy(isBusy = true, errorMessage = null, statusMessage = null) }
        return try {
            val body = JSONObject()
                .put("offer_id", offerId)
                .put("channel", "epay")
                .put("payment_method", paymentMethod)
                .toString()
            val (code, resp, netErr) = cloudRequest(
                method = "POST",
                path = "/v1/products/tally/orders",
                body = body,
                authorized = true,
                extraHeaders = mapOf("Idempotency-Key" to UUID.randomUUID().toString())
            )
            if (code in 200..299) {
                val obj = JSONObject(resp)
                val order = CloudOrderResponse(
                    orderId = obj.optString("order_id", ""),
                    offerId = obj.optString("offer_id", offerId),
                    planId = obj.optString("plan_id", "pro"),
                    channel = obj.optString("channel", "epay"),
                    paymentMethod = obj.optString("payment_method", paymentMethod),
                    currency = obj.optString("currency", "CNY"),
                    amountMinor = obj.optInt("amount_minor", 0),
                    durationDays = obj.optInt("duration_days", 30),
                    status = obj.optString("status", "pending_payment"),
                    checkoutUrl = obj.optString("checkout_url", ""),
                    qrCodeUrl = obj.optString("qr_code_url", "").takeIf { it.isNotBlank() && it != "null" }
                )
                _state.update { it.copy(isBusy = false, activeCheckoutOrder = order, errorMessage = null) }
                order
            } else {
                _state.update { it.copy(isBusy = false, errorMessage = extractError(resp, code, netErr)) }
                null
            }
        } catch (ce: CancellationException) {
            _state.update { it.copy(isBusy = false) }
            throw ce
        } catch (t: Throwable) {
            _state.update { it.copy(isBusy = false, errorMessage = t.message ?: "创建支付订单失败") }
            null
        }
    }

    suspend fun pollOrderPaid(orderId: String): Boolean {
        if (!_state.value.isCloudEnabled || !_state.value.isLoggedIn || orderId.isBlank()) return false
        val (code, resp, _) = cloudRequest("GET", "/v1/products/tally/orders/$orderId", authorized = true)
        if (code !in 200..299) return false
        val status = runCatching { JSONObject(resp).optString("status", "") }.getOrDefault("")
        if (status.equals("paid", ignoreCase = true)) {
            refreshAll()
            _state.update {
                it.copy(
                    activeCheckoutOrder = null,
                    statusMessage = "支付成功，Tally Pro 会员已生效！",
                    errorMessage = null
                )
            }
            return true
        }
        return false
    }

    suspend fun verifyOrderPayment(orderId: String): Boolean {
        if (!_state.value.isCloudEnabled || !_state.value.isLoggedIn || orderId.isBlank()) return false
        _state.update { it.copy(isBusy = true, errorMessage = null) }
        return try {
            val (code, resp, netErr) = cloudRequest(
                method = "POST",
                path = "/v1/products/tally/orders/$orderId/verify",
                body = "{}",
                authorized = true
            )
            if (code in 200..299) {
                val root = JSONObject(resp)
                val orderObj = root.optJSONObject("order")
                val isPaid = orderObj?.optString("status", "").equals("paid", ignoreCase = true)
                if (isPaid) {
                    refreshAll()
                    _state.update {
                        it.copy(
                            isBusy = false,
                            activeCheckoutOrder = null,
                            statusMessage = "支付核验通过，Tally Pro 会员已生效！",
                            errorMessage = null
                        )
                    }
                    true
                } else {
                    _state.update {
                        it.copy(isBusy = false, errorMessage = "暂未收到支付成功回执，如已完成付款请 3 秒后重试")
                    }
                    false
                }
            } else {
                _state.update { it.copy(isBusy = false, errorMessage = extractError(resp, code, netErr)) }
                false
            }
        } catch (ce: CancellationException) {
            _state.update { it.copy(isBusy = false) }
            throw ce
        } catch (t: Throwable) {
            _state.update { it.copy(isBusy = false, errorMessage = t.message ?: "支付状态核验失败") }
            false
        }
    }

    suspend fun logout() {
        stopProRelayLease()
        if (_state.value.isCloudEnabled && !accessToken.isNullOrBlank()) {
            runCatching {
                cloudRequest("POST", "/v1/auth/logout", body = "{}", authorized = true)
            }
        }
        clearSession()
    }

    private suspend fun fetchMe() {
        val (code, resp, _) = cloudRequest("GET", "/v1/me", authorized = true)
        if (code == 401) {
            clearSession()
            return
        }
        if (code !in 200..299) return
        runCatching {
            val obj = JSONObject(resp)
            val accountId = obj.optString("account_id", _state.value.user?.id.orEmpty())
            val username = obj.optString("masked_email", _state.value.user?.identifier.orEmpty())
            val devId = obj.optString("current_device_id", cloudDeviceId)
            if (devId.isNotBlank()) {
                cloudDeviceId = devId
                saveSecret("cloud_device_id", devId)
            }
            val profile = CloudUserProfile(id = accountId, displayName = username, identifier = username)
            saveSecret("user_profile", json.encodeToString(CloudUserProfile.serializer(), profile))
            _state.update { it.copy(user = profile) }
        }
    }

    private suspend fun fetchEntitlement() {
        val (code, resp, _) = cloudRequest("GET", "/v1/products/tally/entitlements", authorized = true)
        if (code == 401) {
            clearSession()
            return
        }
        if (code !in 200..299) return
        applyLiveEntitlementJson(resp)
    }

    suspend fun syncDevices() {
        val (code, resp, _) = cloudRequest("GET", "/v1/products/tally/hosts", authorized = true)
        if (code !in 200..299) return
        runCatching {
            val root = JSONObject(resp)
            val arr = root.optJSONArray("hosts") ?: return
            val seats = root.optJSONObject("seats")
            val maxHosts = root.optInt(
                "max_bound_hosts",
                seats?.optInt("limit", _state.value.entitlement.limits.maxSyncedHosts)
                    ?: _state.value.entitlement.limits.maxSyncedHosts
            ).coerceAtLeast(1)
            val hosts = mutableListOf<BoundHostRecord>()
            val items = mutableListOf<CloudDeviceItem>()
            for (i in 0 until arr.length()) {
                val h = arr.optJSONObject(i) ?: continue
                val hints = h.optJSONObject("connection_hints")
                val directAddrs = hints?.optJSONArray("direct_addrs")
                val lanHint = if (directAddrs != null && directAddrs.length() > 0) directAddrs.optString(0, "") else ""
                val tsIp = hints?.optString("tailscale_ip", "").orEmpty().takeUnless { it == "null" }.orEmpty()
                val devCode = hints?.optString("device_code", "").orEmpty().takeUnless { it == "null" }.orEmpty()
                val statusStr = h.optString("status", "active")
                val quotaState = h.optString("quota_state", "").ifBlank {
                    if (statusStr.equals("suspended", ignoreCase = true)) "frozen_over_quota" else "active"
                }
                val rec = BoundHostRecord(
                    hostId = h.optString("host_id", ""),
                    hostDeviceId = h.optString("host_device_id", ""),
                    displayName = h.optString("display_name", "Tally Host"),
                    platform = h.optString("platform", "macos"),
                    endpointId = h.optString("endpoint_id", ""),
                    deviceCode = devCode,
                    status = statusStr,
                    quotaState = quotaState,
                    online = h.optBoolean("online", false),
                    tailscaleIp = tsIp,
                    lanHint = lanHint
                )
                hosts.add(rec)
                items.add(
                    CloudDeviceItem(
                        deviceId = rec.hostDeviceId.ifBlank { rec.hostId },
                        hostId = rec.hostId,
                        endpointId = rec.endpointId,
                        deviceCode = rec.deviceCode,
                        deviceName = rec.displayName,
                        platform = rec.platform,
                        deviceRole = "host",
                        lanHint = rec.lanHint,
                        tailscaleIp = rec.tailscaleIp,
                        online = rec.online,
                        quotaState = rec.quotaState
                    )
                )
            }
            val activeCount = root.optInt(
                "active_count",
                seats?.optInt("used", hosts.count { it.quotaState != "frozen_over_quota" })
                    ?: hosts.count { it.quotaState != "frozen_over_quota" }
            ).coerceAtLeast(0)
            boundHosts = hosts
            _state.update {
                it.copy(
                    syncedDevices = items,
                    maxBoundHosts = maxHosts,
                    activeHostCount = activeCount
                )
            }
            onDevicesSynced?.invoke(items)
        }
    }

    suspend fun unbindHost(hostId: String): Boolean {
        val clean = hostId.trim()
        if (!_state.value.isCloudEnabled || !_state.value.isLoggedIn || clean.isEmpty()) return false
        _state.update { it.copy(isBusy = true, errorMessage = null, statusMessage = null) }
        val (httpCode, resp, netErr) = cloudRequest(
            method = "DELETE",
            path = "/v1/products/tally/hosts/$clean",
            authorized = true
        )
        return if (httpCode in 200..299) {
            syncDevices()
            _state.update { it.copy(isBusy = false, statusMessage = "已解绑该电脑并释放配额", errorMessage = null) }
            true
        } else {
            _state.update { it.copy(isBusy = false, errorMessage = extractError(resp, httpCode, netErr)) }
            false
        }
    }

    suspend fun activateHost(hostId: String): Boolean {
        val clean = hostId.trim()
        if (!_state.value.isCloudEnabled || !_state.value.isLoggedIn || clean.isEmpty()) return false
        _state.update { it.copy(isBusy = true, errorMessage = null, statusMessage = null) }
        val (httpCode, resp, netErr) = cloudRequest(
            method = "POST",
            path = "/v1/products/tally/hosts/$clean/activate",
            body = "{}",
            authorized = true
        )
        return if (httpCode in 200..299) {
            syncDevices()
            _state.update { it.copy(isBusy = false, statusMessage = "已将该电脑设为当前生效设备", errorMessage = null) }
            true
        } else {
            _state.update { it.copy(isBusy = false, errorMessage = extractError(resp, httpCode, netErr)) }
            false
        }
    }

    // --- Cloud Zero-QR Session Grant (`sgt_...`) & Optional Pro Relay Lease ---

    suspend fun startProRelayLease(targetEndpointOrCode: String, remoteDeviceId: String) {
        prepareCloudSessionForConnect(targetEndpointOrCode, remoteDeviceId, allowRelay = true)
    }

    /**
     * Requests a short-lived cloud session grant (`sgt_...`) so BOTH Free and Pro accounts
     * can one-tap connect to synced desktop hosts without QR scanning or typing a 6-digit PIN.
     * Pro accounts also lease a hosted relay ticket (`allowRelay = true`); Free accounts leave
     * relay empty so Rust automatically probes LAN / Tailscale / P2P direct with zero restriction.
     */
    suspend fun prepareCloudSessionForConnect(
        targetEndpointOrCode: String,
        remoteDeviceId: String,
        allowRelay: Boolean = true,
        cloudHostId: String = "",
        endpointId: String = ""
    ): CloudConnectAuth {
        stopProRelayLease()
        val st = _state.value
        if (!st.isCloudEnabled || !st.isLoggedIn) return CloudConnectAuth()

        if (boundHosts.isEmpty()) {
            syncDevices()
        }
        val cleanTarget = targetEndpointOrCode.trim()
        val cleanDigits = cleanTarget.filter { it.isDigit() }
        val cleanEp = endpointId.trim().ifBlank { cleanTarget.takeIf { it.length == 64 }.orEmpty() }
        val cleanHostId = cloudHostId.trim()
        val matchedHost = boundHosts.firstOrNull {
            (cleanHostId.isNotBlank() && it.hostId == cleanHostId) ||
                (cleanEp.length == 64 && it.endpointId.equals(cleanEp, ignoreCase = true)) ||
                (cleanDigits.length == 9 && it.deviceCode.filter { c -> c.isDigit() } == cleanDigits) ||
                (remoteDeviceId.isNotBlank() && (it.hostDeviceId == remoteDeviceId || it.hostId == remoteDeviceId))
        }
        if (matchedHost == null || matchedHost.hostId.isBlank() || matchedHost.endpointId.length != 64) {
            return CloudConnectAuth()
        }

        val canRelay = allowRelay && st.entitlement.features.proRelay
        val sessionBody = JSONObject()
            .put("host_id", matchedHost.hostId)
            .put("scope", "control")
            .put("network_mode", if (canRelay) "relay" else "direct")
            .toString()
        val (sCode, sResp, sNetErr) = cloudRequest("POST", "/v1/products/tally/sessions", body = sessionBody, authorized = true)
        if (sCode !in 200..299) {
            return CloudConnectAuth(
                failure = ConnectionFailurePolicy.classifyCloudError(
                    httpCode = sCode,
                    responseBody = sResp,
                    matchedHostOnline = matchedHost.online,
                    isRelayLease = false
                ),
                failureDetail = extractError(sResp, sCode, sNetErr)
            )
        }
        val sObj = runCatching { JSONObject(sResp) }.getOrNull() ?: return CloudConnectAuth(
            failure = CloudConnectFailure.SESSION_FAILED
        )
        val sessionId = sObj.optString("session_id", "")
        val grantToken = sObj.optString("grant_token", "")
        if (sessionId.isBlank()) return CloudConnectAuth(grantToken = grantToken)
        activeSessionId = sessionId

        var relayActive = false
        var leaseFailure = CloudConnectFailure.NONE
        var leaseDetail = ""
        if (canRelay) {
            val (_, mobileEndpointId) = deviceIdentityProvider?.invoke() ?: ("" to "")
            if (mobileEndpointId.length == 64) {
                val leaseRes = leaseRelayTicketOnce(
                    mobileEndpointId = mobileEndpointId,
                    hostEndpointId = matchedHost.endpointId,
                    hostId = matchedHost.hostId,
                    sessionId = sessionId,
                    matchedHostOnline = matchedHost.online
                )
                relayActive = leaseRes.first
                leaseFailure = leaseRes.second
                leaseDetail = leaseRes.third
                if (relayActive) {
                    relayLeaseJob = scope.launch {
                        var tick = 0
                        while (isActive) {
                            delay(35_000L)
                            tick += 1
                            if (tick % 2 == 0 && activeSessionId.isNotBlank()) {
                                runCatching {
                                    cloudRequest("POST", "/v1/products/tally/sessions/$activeSessionId/renew", body = "{}", authorized = true)
                                }
                            }
                            if (activeSessionId.isNotBlank()) {
                                leaseRelayTicketOnce(
                                    mobileEndpointId = mobileEndpointId,
                                    hostEndpointId = matchedHost.endpointId,
                                    hostId = matchedHost.hostId,
                                    sessionId = activeSessionId,
                                    matchedHostOnline = matchedHost.online
                                )
                            }
                        }
                    }
                }
            } else {
                leaseFailure = CloudConnectFailure.RELAY_LEASE_FAILED
            }
        }
        return CloudConnectAuth(
            grantToken = grantToken,
            relayActive = relayActive,
            failure = if (canRelay && !relayActive) leaseFailure else CloudConnectFailure.NONE,
            failureDetail = if (canRelay && !relayActive) leaseDetail else ""
        )
    }

    fun stopProRelayLease() {
        relayLeaseJob?.cancel()
        relayLeaseJob = null
        activeSessionId = ""
        activeRelayTicket = ""
    }

    private suspend fun leaseRelayTicketOnce(
        mobileEndpointId: String,
        hostEndpointId: String,
        hostId: String,
        sessionId: String,
        matchedHostOnline: Boolean
    ): Triple<Boolean, CloudConnectFailure, String> {
        val bodyObj = JSONObject()
            .put("endpoint", mobileEndpointId)
            .put("host", hostEndpointId)
            .put("host_id", hostId)
            .put("session_id", sessionId)
        if (activeRelayTicket.isNotBlank()) {
            bodyObj.put("ticket", activeRelayTicket)
        }
        val (code, resp, netErr) = cloudRequest("POST", "/v1/products/tally/relay/lease", body = bodyObj.toString(), authorized = true)
        if (code !in 200..299) {
            return Triple(
                false,
                ConnectionFailurePolicy.classifyCloudError(
                    httpCode = code,
                    responseBody = resp,
                    matchedHostOnline = matchedHostOnline,
                    isRelayLease = true
                ),
                extractError(resp, code, netErr)
            )
        }
        val parsed = runCatching {
            val obj = JSONObject(resp)
            val ticket = obj.optString("ticket", "")
            val relayUrl = obj.optString("relay_url", "").trim()
            val ttlSec = obj.optInt("ttl_seconds", 55)
            val udpEnabled = if (obj.has("udp_relay_enabled")) obj.optBoolean("udp_relay_enabled", true) else true
            val udpPort = if (udpEnabled) obj.optInt("udp_relay_port", 7842).coerceIn(0, 65535) else 0
            if (ticket.isBlank() || relayUrl.isBlank()) return@runCatching false
            val relayPool = buildList {
                add(relayUrl)
                obj.optJSONArray("relay_urls")?.let { arr ->
                    for (i in 0 until arr.length()) {
                        val u = arr.optString(i, "").trim()
                        if (u.isNotEmpty() && none { it.equals(u, ignoreCase = true) }) add(u)
                    }
                }
            }
            activeRelayTicket = ticket
            val token = RelayTokenResponse(
                coordUrl = "",
                relayUrl = relayUrl,
                relayUrls = relayPool,
                relayAuthToken = ticket,
                relayProfile = "pro",
                expiresAtMs = System.currentTimeMillis() + ttlSec * 1000L,
                udpRelayEnabled = udpEnabled,
                udpRelayPort = udpPort
            )
            _state.update { it.copy(relayToken = token) }
            onRelayTokenUpdated?.invoke(token)
            true
        }.getOrDefault(false)
        return if (parsed) {
            Triple(true, CloudConnectFailure.NONE, "")
        } else {
            Triple(false, CloudConnectFailure.RELAY_LEASE_FAILED, "")
        }
    }

    // --- Entitlement mapping ---

    private fun applyLiveEntitlementJson(raw: String) {
        runCatching {
            val obj = JSONObject(raw)
            val planId = obj.optString("plan_id", "free").lowercase()
            val status = obj.optString("status", "active").lowercase()
            val expiresRaw = obj.optString("expires_at", "").takeUnless { it == "null" }.orEmpty()
            val caps = obj.optJSONObject("capabilities")
            val quotas = obj.optJSONObject("quotas")
            val hostedRelay = caps?.optBoolean("hosted_relay", planId == "pro") ?: (planId == "pro")
            val highFps = caps?.optBoolean("high_fps", true) ?: true
            val highFpsLimitedFree = caps?.optBoolean("high_fps_limited_free", false) ?: false
            val maxHosts = quotas?.optInt("max_bound_hosts", if (planId == "pro") 4 else 1) ?: (if (planId == "pro") 4 else 1)
            val isProPlan = planId == "pro" && (status == "active" || status == "trialing")
            val now = System.currentTimeMillis()
            val payload = EntitlementPayload(
                schemaVersion = 2,
                userId = _state.value.user?.id.orEmpty(),
                plan = if (isProPlan) "pro" else "free",
                planStatus = status,
                issuedAtMs = now,
                expiresAtMs = now + 86_400_000L,
                graceUntilMs = now + 3L * 86_400_000L,
                features = EntitlementFeatures(
                    managedAi = true,
                    managedStt = true,
                    proRelay = hostedRelay,
                    accountDeviceSync = true,
                    cloudBlindPush = caps?.optBoolean("hosted_alerts", true) ?: true,
                    mobileTeleprompter = true,
                    highFps = highFps,
                    highFpsLimitedFree = highFpsLimitedFree
                ),
                limits = EntitlementLimits(
                    maxSyncedHosts = maxHosts,
                    maxSyncedMobiles = if (isProPlan) 5 else 1,
                    relayProfile = if (hostedRelay) "pro" else "economy",
                    relayMaxBitrateBps = if (hostedRelay) 8_000_000 else 1_500_000,
                    relayMaxFps = if (hostedRelay) 60 else 20,
                    relayMaxLongEdge = if (hostedRelay) 2560 else 1600,
                    dailyRemoteCommands = if (isProPlan) 9999 else 20,
                    dailyPushLimit = if (isProPlan) 9999 else 30,
                    teleprompterFreeMinutes = if (isProPlan) 9999 else 5
                ),
                usage = EntitlementUsage(
                    aiCreditsUsed = 0,
                    aiCreditsTotal = if (isProPlan) 1000 else 30,
                    sttMinutesUsed = 0,
                    sttMinutesTotal = if (isProPlan) 600 else 30,
                    syncedDevicesCount = _state.value.syncedDevices.size
                )
            )
            val expiresDisplay = formatIsoDateShort(expiresRaw)
            val trialAvail = obj.optBoolean("trial_available", false)
            prefs.edit()
                .putString("cached_live_entitlement_v2", raw)
                .apply()
            _state.update {
                it.copy(
                    entitlement = payload,
                    maxBoundHosts = maxHosts,
                    planExpiresAtText = expiresDisplay,
                    trialAvailable = trialAvail
                )
            }
            obj.optJSONObject("network")?.let { netObj ->
                val coordUrl = netObj.optString("coord_url", "").trim().trimEnd('/')
                val domains = netObj.optJSONArray("direct_domains")?.let { arr ->
                    (0 until arr.length()).mapNotNull { i -> arr.optString(i).trim().takeIf(String::isNotEmpty) }
                }.orEmpty()
                latestNetworkConfig = coordUrl to domains
                onNetworkConfigUpdated?.invoke(coordUrl, domains)
            }
        }
    }

    private fun formatIsoDateShort(iso: String): String {
        if (iso.isBlank()) return ""
        val idx = iso.indexOf('T')
        return if (idx >= 10) iso.substring(0, 10) else iso.take(10)
    }

    private fun restoreCachedSession() {
        val cfg = _state.value.config
        if (!cfg.isEnabled) return
        accessToken = loadSecret("access_token")
        cloudDeviceId = loadSecret("cloud_device_id").orEmpty()
        val user = loadSecret("user_profile")?.let {
            runCatching { json.decodeFromString(CloudUserProfile.serializer(), it) }.getOrNull()
        }
        if (user != null && !accessToken.isNullOrBlank()) {
            _state.update { it.copy(user = user) }
            prefs.getString("cached_live_entitlement_v2", null)?.let { cachedRaw ->
                applyLiveEntitlementJson(cachedRaw)
            }
        }
    }

    private fun clearSession() {
        stopProRelayLease()
        accessToken = null
        cloudDeviceId = ""
        boundHosts = emptyList()
        latestNetworkConfig = null
        prefs.edit()
            .remove("sec_access_token")
            .remove("sec_cloud_device_id")
            .remove("sec_user_profile")
            .remove("cached_live_entitlement_v2")
            .apply()
        _state.update {
            it.copy(
                user = null,
                entitlement = EntitlementPayload.freeFallback(),
                relayToken = null,
                syncedDevices = emptyList(),
                maxBoundHosts = 1,
                activeHostCount = 0,
                planExpiresAtText = "",
                isBusy = false,
                errorMessage = null,
                statusMessage = null
            )
        }
        onSessionCleared?.invoke()
        onRelayTokenUpdated?.invoke(null)
    }

    // --- Pinned Rust HTTP Transport (`openuu_cloud_http_request_json`) ---

    private suspend fun cloudRequest(
        method: String,
        path: String,
        body: String? = null,
        authorized: Boolean = true,
        extraHeaders: Map<String, String> = emptyMap(),
        timeoutMs: Int = 15_000
    ): Triple<Int, String, String> = withContext(Dispatchers.IO) {
        val headersObj = JSONObject()
        if (body != null) {
            headersObj.put("Content-Type", "application/json")
        }
        if (authorized) {
            accessToken?.takeIf { it.isNotBlank() }?.let {
                headersObj.put("Authorization", "Bearer $it")
            }
        }
        extraHeaders.forEach { (k, v) -> headersObj.put(k, v) }

        val reqObj = JSONObject()
            .put("method", method)
            .put("url", _state.value.config.normalizedUrl + path)
            .put("headers", headersObj)
            .put("timeout_ms", timeoutMs.coerceIn(1_000, 60_000))
        if (body != null) {
            reqObj.put("body", body)
        }

        val rawResp = OpenUUNativeBridge.cloudHttpRequestJsonSafe(reqObj.toString())
        val parsed = runCatching { JSONObject(rawResp) }.getOrNull()
        val status = parsed?.optInt("status", 0) ?: 0
        val respBody = parsed?.optString("body", "") ?: ""
        val err = parsed?.optString("error", "") ?: "native response parse error"
        Triple(status, respBody, err)
    }

    fun currentAccessToken(): String = accessToken.orEmpty()
    fun currentCloudUrl(): String = _state.value.config.cloudUrl.trim().trimEnd('/')

    fun claimFreeTrialAsync(onClaimed: () -> Unit = {}) {
        if (!_state.value.isCloudEnabled || !_state.value.isLoggedIn) return
        scope.launch {
            _state.update { it.copy(isBusy = true, errorMessage = null, statusMessage = null) }
            val (code, resp, netErr) = cloudRequest(
                "POST",
                "/v1/products/tally/trials",
                body = JSONObject().put("offer_id", "trial").toString(),
                authorized = true
            )
            if (code in 200..299) {
                _state.update {
                    it.copy(
                        isBusy = false,
                        trialAvailable = false,
                        statusMessage = "7 天 Pro 免费体验已生效！"
                    )
                }
                refreshAll()
                onClaimed()
            } else {
                _state.update {
                    it.copy(
                        isBusy = false,
                        errorMessage = extractError(resp, code, netErr)
                    )
                }
            }
        }
    }

    suspend fun fetchOfflineInboxAlerts(
        sinceMs: Long = 0L,
        waitSeconds: Int = 0,
        phases: String = ""
    ): List<CloudInboxAlertItem> {
        if (!_state.value.isCloudEnabled || !_state.value.isLoggedIn) return emptyList()
        val clampedWait = waitSeconds.coerceIn(0, 30)
        val query = buildString {
            append("/v1/tally/inbox-alerts?since_ms=").append(sinceMs.coerceAtLeast(0L))
            append("&unread_only=true&limit=30")
            if (clampedWait > 0) append("&wait_seconds=").append(clampedWait)
            val cleanPhases = phases.trim()
            if (cleanPhases.isNotEmpty()) append("&phases=").append(cleanPhases)
        }
        val (code, resp, _) = cloudRequest(
            "GET",
            query,
            authorized = true,
            timeoutMs = if (clampedWait > 0) (clampedWait + 10) * 1000 else 15_000
        )
        if (code !in 200..299) return emptyList()
        return runCatching {
            val arr = JSONObject(resp).optJSONArray("alerts") ?: return@runCatching emptyList()
            buildList {
                for (i in 0 until arr.length()) {
                    val o = arr.optJSONObject(i) ?: continue
                    val id = o.optString("id", "").trim()
                    if (id.isEmpty()) continue
                    add(
                        CloudInboxAlertItem(
                            id = id,
                            hostDeviceId = o.optString("host_device_id", ""),
                            hostName = o.optString("host_name", ""),
                            eventRef = o.optString("event_ref", ""),
                            sessionId = o.optString("session_id", ""),
                            agentName = o.optString("agent_name", ""),
                            projectName = o.optString("project_name", ""),
                            phase = o.optString("phase", "completed"),
                            title = o.optString("title", ""),
                            body = o.optString("body", ""),
                            occurredAtMs = o.optLong("occurred_at_ms", System.currentTimeMillis()),
                            read = o.optBoolean("read", false)
                        )
                    )
                }
            }
        }.getOrDefault(emptyList())
    }

    suspend fun ackOfflineInboxAlerts(alertIds: List<String>) {
        if (alertIds.isEmpty() || !_state.value.isCloudEnabled || !_state.value.isLoggedIn) return
        val arr = org.json.JSONArray()
        alertIds.forEach { arr.put(it) }
        cloudRequest(
            "POST",
            "/v1/tally/inbox-alerts/ack",
            body = JSONObject().put("alert_ids", arr).toString(),
            authorized = true
        )
    }

    private fun extractError(resp: String, httpCode: Int, netErr: String): String {
        if (httpCode == 0 && netErr.isNotBlank()) {
            return "无法连接 Tally Cloud：$netErr"
        }
        val parsed = runCatching {
            val obj = JSONObject(resp)
            val detail = obj.opt("detail")
            val detailStr = when (detail) {
                is String -> detail
                is JSONObject -> detail.optString("message").ifBlank { detail.optString("error") }
                else -> ""
            }
            obj.optString("message")
                .ifBlank { detailStr }
                .ifBlank { obj.optString("error") }
                .ifBlank { obj.optString("code") }
        }.getOrNull()
        return when {
            !parsed.isNullOrBlank() -> when (parsed) {
                "invalid_credentials" -> "用户名或密码错误"
                "username_taken" -> "该用户名已被注册"
                "code_already_redeemed" -> "该卡密已被兑换"
                "code_invalid", "code_not_found" -> "卡密无效或不存在"
                "code_expired" -> "该卡密已过期"
                "rate_limited" -> "请求过于频繁，请稍后再试"
                else -> parsed
            }
            else -> "请求失败 (HTTP $httpCode)"
        }
    }

    // Android Keystore AES/GCM encryption for persisted cloud tokens
    private fun getOrCreateKey(): SecretKey? = runCatching {
        val alias = "tally_cloud_secret_key_v1"
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(alias, null) as? SecretKey) ?: run {
            val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
            gen.init(
                KeyGenParameterSpec.Builder(
                    alias,
                    KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
                )
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setKeySize(256)
                    .build()
            )
            gen.generateKey()
        }
    }.getOrNull()

    private fun saveSecret(name: String, plain: String) {
        val key = getOrCreateKey()
        val stored = if (key != null) {
            runCatching {
                val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                cipher.init(Cipher.ENCRYPT_MODE, key)
                val iv = cipher.iv
                val ct = cipher.doFinal(plain.toByteArray(StandardCharsets.UTF_8))
                "gcm:" + Base64.encodeToString(iv, Base64.NO_WRAP) + ":" + Base64.encodeToString(ct, Base64.NO_WRAP)
            }.getOrElse { "raw:$plain" }
        } else {
            "raw:$plain"
        }
        prefs.edit().putString("sec_$name", stored).apply()
    }

    private fun loadSecret(name: String): String? =
        decryptStoredSecret(prefs.getString("sec_$name", null))

    companion object {
        private const val CLOUD_PREFS_NAME = "tally_cloud_session_v1"
        private const val KEYSTORE_ALIAS = "tally_cloud_secret_key_v1"

        private fun existingKey(): SecretKey? = runCatching {
            val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            ks.getKey(KEYSTORE_ALIAS, null) as? SecretKey
        }.getOrNull()

        private fun decryptStoredSecret(stored: String?): String? {
            if (stored.isNullOrEmpty()) return null
            if (stored.startsWith("raw:")) return stored.removePrefix("raw:")
            if (stored.startsWith("gcm:")) {
                val parts = stored.split(":")
                if (parts.size == 3) {
                    val key = existingKey() ?: return null
                    return runCatching {
                        val iv = Base64.decode(parts[1], Base64.NO_WRAP)
                        val ct = Base64.decode(parts[2], Base64.NO_WRAP)
                        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, iv))
                        String(cipher.doFinal(ct), StandardCharsets.UTF_8)
                    }.getOrNull()
                }
            }
            return null
        }

        /**
         * Reads the persisted access token directly from Keystore-backed SharedPreferences so
         * background services (e.g. `START_STICKY` restarts of `TallyAlertKeepAliveService`) can
         * recover cleanly even when Android restarts them with a null Intent.
         */
        fun readPersistedAccessToken(context: Context): String {
            val p = context.getSharedPreferences(CLOUD_PREFS_NAME, Context.MODE_PRIVATE)
            return decryptStoredSecret(p.getString("sec_access_token", null)).orEmpty().trim()
        }

        fun readPersistedCloudUrl(): String {
            val raw = OpenUUNativeBridge.getCloudConfigJsonSafe()
            return runCatching {
                JSONObject(raw).optString("cloud_url", "").trim().trimEnd('/')
            }.getOrDefault("")
        }
    }
}
