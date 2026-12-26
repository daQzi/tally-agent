package app.dingpin.remote.core.notify

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.Network
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import app.dingpin.remote.MainActivity
import app.dingpin.remote.R
import app.dingpin.remote.core.cloud.CloudAccountRepository
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONArray
import org.json.JSONObject
import ren.onekb.openuu.OpenUUNativeBridge

/**
 * Low-power foreground guard that holds an event-driven long-poll (`wait_seconds=25`)
 * against Tally Cloud's account-scoped offline inbox over Rust's pinned-CA HTTP bridge.
 *
 * Designed for Chinese OEM ROMs (without GMS/FCM):
 * - Zero server idle DB polling (Cloud wakes the long-poll immediately via in-memory event hub).
 * - Recovers seamlessly across Android `START_STICKY` null-intent restarts using Keystore-backed credentials.
 * - Immediately wakes backoff retries via `ConnectivityManager.NetworkCallback` on network recovery.
 * - Supports an optional 1-hour capped `PARTIAL_WAKE_LOCK` ("锁屏加强接收") and lock-screen privacy masking.
 */
class TallyAlertKeepAliveService : Service() {
    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var pollJob: Job? = null
    private val seenAlertIds = LinkedHashSet<String>()
    private val networkWakeChannel = Channel<Unit>(Channel.CONFLATED)
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        registerNetworkCallback()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopSelf()
            return START_NOT_STICKY
        }

        val mobilePrefs = getSharedPreferences(MOBILE_PREFS_NAME, Context.MODE_PRIVATE)
        val guardEnabled = mobilePrefs.getBoolean(KEY_OFFLINE_PUSH_GUARD, true)
        if (!guardEnabled) {
            stopSelf()
            return START_NOT_STICKY
        }

        val cloudUrl = intent?.getStringExtra(EXTRA_CLOUD_URL)?.trim()?.trimEnd('/')
            ?.takeIf { it.isNotEmpty() }
            ?: CloudAccountRepository.readPersistedCloudUrl()
        var currentToken = intent?.getStringExtra(EXTRA_ACCESS_TOKEN)?.trim()
            ?.takeIf { it.isNotEmpty() }
            ?: CloudAccountRepository.readPersistedAccessToken(applicationContext)

        if (cloudUrl.isEmpty() || currentToken.isEmpty()) {
            stopSelf()
            return START_NOT_STICKY
        }

        val wakeBoostEnabled = intent?.getBooleanExtra(
            EXTRA_WAKE_BOOST,
            mobilePrefs.getBoolean(KEY_OFFLINE_WAKE_BOOST, false)
        ) ?: mobilePrefs.getBoolean(KEY_OFFLINE_WAKE_BOOST, false)

        updateWakeBoostLock(wakeBoostEnabled)
        ensureGuardChannel()
        val notif = buildForegroundNotification(wakeBoostEnabled)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(GUARD_NOTIF_ID, notif, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            startForeground(GUARD_NOTIF_ID, notif)
        }

        pollJob?.cancel()
        pollJob = serviceScope.launch {
            var cursorMs = System.currentTimeMillis() - 60_000L
            var backoffMs = 2_000L
            while (isActive) {
                var nextDelayMs = 300L
                val result = runCatching {
                    val req = JSONObject()
                        .put("method", "GET")
                        .put(
                            "url",
                            "$cloudUrl/v1/tally/inbox-alerts?since_ms=$cursorMs&unread_only=true&limit=20&wait_seconds=$LONG_POLL_WAIT_SECONDS"
                        )
                        .put("timeout_ms", (LONG_POLL_WAIT_SECONDS + 10) * 1000)
                        .put(
                            "headers",
                            JSONObject()
                                .put("Authorization", "Bearer $currentToken")
                                .put("Accept", "application/json")
                        )
                        .toString()
                    JSONObject(OpenUUNativeBridge.cloudHttpRequestJsonSafe(req))
                }
                val respObj = result.getOrNull()
                val status = respObj?.optInt("status", 0) ?: 0

                if (status == 401 || status == 403) {
                    // Check if user re-authenticated with a fresh token before giving up.
                    val latestToken = CloudAccountRepository.readPersistedAccessToken(applicationContext)
                    if (latestToken.isNotEmpty() && latestToken != currentToken) {
                        currentToken = latestToken
                        backoffMs = 2_000L
                        delay(400L)
                        continue
                    }
                    stopSelf()
                    return@launch
                }

                if (status in 200..299 && respObj != null) {
                    backoffMs = 2_000L
                    val hideDetails = getSharedPreferences(MOBILE_PREFS_NAME, Context.MODE_PRIVATE)
                        .getBoolean(KEY_ALERT_HIDE_DETAILS, false)
                    runCatching {
                        val body = JSONObject(respObj.optString("body", "{}"))
                        val arr = body.optJSONArray("alerts")
                        val ackIds = JSONArray()
                        if (arr != null) {
                            for (i in 0 until arr.length()) {
                                val item = arr.optJSONObject(i) ?: continue
                                val id = item.optString("id", "").trim()
                                if (id.isEmpty() || !seenAlertIds.add(id)) continue
                                if (seenAlertIds.size > 256) {
                                    seenAlertIds.remove(seenAlertIds.first())
                                }
                                val occurredMs = item.optLong("occurred_at_ms", System.currentTimeMillis())
                                if (occurredMs > cursorMs) cursorMs = occurredMs
                                val agentName = item.optString("agent_name", "").ifBlank { "Tally Agent" }
                                val projectName = item.optString("project_name", "")
                                val hostName = item.optString("host_name", "")
                                val title = listOf(agentName, projectName.ifBlank { hostName })
                                    .filter { it.isNotBlank() }
                                    .distinct()
                                    .joinToString(" · ")
                                val subtitle = item.optString("title", "").ifBlank { "有新的编程助手提醒" }
                                val bodyText = item.optString("body", "").ifBlank { subtitle }
                                val sessionId = item.optString("session_id", "")
                                WatchAlertNotifier.notifyAgentAlert(
                                    context = applicationContext,
                                    title = title,
                                    subtitle = subtitle,
                                    body = bodyText,
                                    timestampMs = occurredMs,
                                    sessionId = sessionId,
                                    hideDetails = hideDetails
                                )
                                ackIds.put(id)
                            }
                        }
                        if (ackIds.length() > 0) {
                            val ackReq = JSONObject()
                                .put("method", "POST")
                                .put("url", "$cloudUrl/v1/tally/inbox-alerts/ack")
                                .put("timeout_ms", 8_000)
                                .put(
                                    "headers",
                                    JSONObject()
                                        .put("Authorization", "Bearer $currentToken")
                                        .put("Content-Type", "application/json")
                                )
                                .put("body", JSONObject().put("alert_ids", ackIds).toString())
                                .toString()
                            OpenUUNativeBridge.cloudHttpRequestJsonSafe(ackReq)
                        }
                    }
                    nextDelayMs = 300L
                } else {
                    // Network outage or 5xx: back off cleanly, waking instantly if network recovers.
                    nextDelayMs = backoffMs
                    backoffMs = (backoffMs * 2L).coerceAtMost(30_000L)
                }

                if (nextDelayMs <= 500L) {
                    delay(nextDelayMs)
                } else {
                    // Drain stale wake signals then wait up to nextDelayMs or until network recovers.
                    while (networkWakeChannel.tryReceive().isSuccess) { /* drain */ }
                    withTimeoutOrNull(nextDelayMs) {
                        networkWakeChannel.receive()
                    }
                }
            }
        }
        return START_STICKY
    }

    override fun onDestroy() {
        unregisterNetworkCallback()
        releaseWakeBoostLock()
        pollJob?.cancel()
        serviceScope.cancel()
        super.onDestroy()
    }

    private fun registerNetworkCallback() {
        runCatching {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return
            val cb = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    networkWakeChannel.trySend(Unit)
                }
            }
            cm.registerDefaultNetworkCallback(cb)
            networkCallback = cb
        }
    }

    private fun unregisterNetworkCallback() {
        val cb = networkCallback ?: return
        networkCallback = null
        runCatching {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            cm?.unregisterNetworkCallback(cb)
        }
    }

    private fun updateWakeBoostLock(enabled: Boolean) {
        if (!enabled) {
            releaseWakeBoostLock()
            return
        }
        runCatching {
            val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return
            val existing = wakeLock
            if (existing != null && existing.isHeld) {
                existing.release()
            }
            val lock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "tally:alert_keepalive_boost").apply {
                setReferenceCounted(false)
                // Hard 1-hour cap to protect battery life.
                acquire(MAX_WAKE_BOOST_MS)
            }
            wakeLock = lock
        }
    }

    private fun releaseWakeBoostLock() {
        val lock = wakeLock ?: return
        wakeLock = null
        runCatching {
            if (lock.isHeld) lock.release()
        }
    }

    private fun ensureGuardChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val mgr = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        if (mgr.getNotificationChannel(GUARD_CHANNEL_ID) == null) {
            val ch = NotificationChannel(
                GUARD_CHANNEL_ID,
                "离线消息后台守护",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "断开电脑连接后保持接收云端 Agent 提醒通知"
                setShowBadge(false)
            }
            mgr.createNotificationChannel(ch)
        }
    }

    private fun buildForegroundNotification(wakeBoostEnabled: Boolean) =
        NotificationCompat.Builder(this, GUARD_CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_launcher_foreground)
            .setContentTitle("Tally Agent 离线提醒守护中")
            .setContentText(
                if (wakeBoostEnabled) {
                    "锁屏加强接收中（最长 1 小时自动省电），及时推送 Agent 提醒"
                } else {
                    "事件驱动低功耗待命中，电脑离线或锁屏也能及时收到提醒"
                }
            )
            .setOngoing(true)
            .setSilent(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setContentIntent(
                PendingIntent.getActivity(
                    this,
                    GUARD_NOTIF_ID,
                    Intent(this, MainActivity::class.java).apply {
                        flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
                    },
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                )
            )
            .build()

    companion object {
        private const val GUARD_CHANNEL_ID = "tally_offline_push_guard"
        private const val GUARD_NOTIF_ID = 43011
        private const val LONG_POLL_WAIT_SECONDS = 25
        private const val MAX_WAKE_BOOST_MS = 60L * 60L * 1000L
        private const val MOBILE_PREFS_NAME = "dingpin_openuu_prefs"
        private const val KEY_OFFLINE_PUSH_GUARD = "offline_push_guard_enabled"
        private const val KEY_OFFLINE_WAKE_BOOST = "offline_wake_boost_enabled"
        private const val KEY_ALERT_HIDE_DETAILS = "alert_hide_details"
        private const val ACTION_STOP = "app.dingpin.remote.action.STOP_ALERT_GUARD"
        private const val EXTRA_CLOUD_URL = "cloud_url"
        private const val EXTRA_ACCESS_TOKEN = "access_token"
        private const val EXTRA_WAKE_BOOST = "wake_boost"

        fun start(
            context: Context,
            cloudUrl: String,
            accessToken: String,
            wakeBoost: Boolean = false
        ) {
            if (cloudUrl.isBlank() || accessToken.isBlank()) return
            val intent = Intent(context, TallyAlertKeepAliveService::class.java).apply {
                putExtra(EXTRA_CLOUD_URL, cloudUrl)
                putExtra(EXTRA_ACCESS_TOKEN, accessToken)
                putExtra(EXTRA_WAKE_BOOST, wakeBoost)
            }
            runCatching { ContextCompat.startForegroundService(context, intent) }
        }

        fun stop(context: Context) {
            runCatching {
                context.stopService(Intent(context, TallyAlertKeepAliveService::class.java))
            }
        }
    }
}
