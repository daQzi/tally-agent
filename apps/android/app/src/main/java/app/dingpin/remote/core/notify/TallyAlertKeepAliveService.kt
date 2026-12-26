package app.dingpin.remote.core.notify

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import app.dingpin.remote.MainActivity
import app.dingpin.remote.R
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject
import ren.onekb.openuu.OpenUUNativeBridge

/**
 * Optional low-power foreground guard that polls Tally Cloud's account-scoped offline inbox
 * over Rust's pinned-CA HTTP bridge, so disconnected / backgrounded Android devices on Chinese
 * OEM ROMs (without Google GMS/FCM) still receive high-priority Agent alerts.
 */
class TallyAlertKeepAliveService : Service() {
    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var pollJob: Job? = null
    private val seenAlertIds = LinkedHashSet<String>()

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopSelf()
            return START_NOT_STICKY
        }
        val cloudUrl = intent?.getStringExtra(EXTRA_CLOUD_URL)?.trim()?.trimEnd('/').orEmpty()
        val accessToken = intent?.getStringExtra(EXTRA_ACCESS_TOKEN)?.trim().orEmpty()
        if (cloudUrl.isEmpty() || accessToken.isEmpty()) {
            stopSelf()
            return START_NOT_STICKY
        }

        ensureGuardChannel()
        val notif = buildForegroundNotification()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(GUARD_NOTIF_ID, notif, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            startForeground(GUARD_NOTIF_ID, notif)
        }

        pollJob?.cancel()
        pollJob = serviceScope.launch {
            var cursorMs = System.currentTimeMillis() - 60_000L
            while (isActive) {
                runCatching {
                    val req = JSONObject()
                        .put("method", "GET")
                        .put("url", "$cloudUrl/v1/tally/inbox-alerts?since_ms=$cursorMs&unread_only=true&limit=20")
                        .put("timeout_ms", 10_000)
                        .put(
                            "headers",
                            JSONObject()
                                .put("Authorization", "Bearer $accessToken")
                                .put("Accept", "application/json")
                        )
                        .toString()
                    val respObj = JSONObject(OpenUUNativeBridge.cloudHttpRequestJsonSafe(req))
                    val status = respObj.optInt("status", 0)
                    if (status == 401 || status == 403) {
                        stopSelf()
                        return@launch
                    }
                    if (status in 200..299) {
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
                                    sessionId = sessionId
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
                                        .put("Authorization", "Bearer $accessToken")
                                        .put("Content-Type", "application/json")
                                )
                                .put("body", JSONObject().put("alert_ids", ackIds).toString())
                                .toString()
                            OpenUUNativeBridge.cloudHttpRequestJsonSafe(ackReq)
                        }
                    }
                }
                delay(15_000L)
            }
        }
        return START_STICKY
    }

    override fun onDestroy() {
        pollJob?.cancel()
        serviceScope.cancel()
        super.onDestroy()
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

    private fun buildForegroundNotification() =
        NotificationCompat.Builder(this, GUARD_CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_launcher_foreground)
            .setContentTitle("Tally Agent 离线提醒守护中")
            .setContentText("电脑断开连接时仍会及时推送 Agent 完成与待确认消息")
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
        private const val ACTION_STOP = "app.dingpin.remote.action.STOP_ALERT_GUARD"
        private const val EXTRA_CLOUD_URL = "cloud_url"
        private const val EXTRA_ACCESS_TOKEN = "access_token"

        fun start(context: Context, cloudUrl: String, accessToken: String) {
            if (cloudUrl.isBlank() || accessToken.isBlank()) return
            val intent = Intent(context, TallyAlertKeepAliveService::class.java).apply {
                putExtra(EXTRA_CLOUD_URL, cloudUrl)
                putExtra(EXTRA_ACCESS_TOKEN, accessToken)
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
