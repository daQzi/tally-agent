package app.dingpin.remote.core.notify

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.util.Base64
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import app.dingpin.remote.MainActivity
import app.dingpin.remote.R
import app.dingpin.remote.core.protocol.RemoteWatchAlertPush
import app.dingpin.remote.ui.components.stripMarkdownForPreview

object WatchAlertNotifier {
    const val CHANNEL_ID = "dingpin_watch_alerts"

    fun ensureChannel(context: Context) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
            if (nm.getNotificationChannel(CHANNEL_ID) == null) {
                val channel = NotificationChannel(
                    CHANNEL_ID,
                    "盯屏与 AI 提醒",
                    NotificationManager.IMPORTANCE_HIGH
                ).apply {
                    description = "应用异常或关键动态提醒，点击查看对应记录"
                    enableVibration(true)
                }
                nm.createNotificationChannel(channel)
            }
        }
    }

    fun notify(context: Context, alert: RemoteWatchAlertPush, deviceId: String) {
        ensureChannel(context)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val granted = ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.POST_NOTIFICATIONS
            ) == PackageManager.PERMISSION_GRANTED
            if (!granted) return
        }

        val intent = Intent(
            Intent.ACTION_VIEW,
            Uri.Builder().scheme("tally").authority("alert")
                .appendQueryParameter("device", deviceId)
                .appendQueryParameter("pin", alert.pinId)
                .appendQueryParameter("entry", alert.alertId).build(),
            context,
            MainActivity::class.java
        ).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }

        val pendingIntent = PendingIntent.getActivity(
            context,
            "$deviceId:${alert.pinId}:${alert.alertId}".hashCode(),
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val bodyText = stripMarkdownForPreview(alert.summary).ifBlank { "点击查看 ${alert.appName} 的记录" }
        val bitmap = decodeThumbnailBitmap(alert.thumbnailBase64)

        val builder = NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_launcher_foreground)
            .setContentTitle("${alert.appName} · ${alert.headline}")
            .setContentText(bodyText)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_MESSAGE)
            .setAutoCancel(true)
            .setContentIntent(pendingIntent)

        if (bitmap != null) {
            builder.setLargeIcon(bitmap)
            builder.setStyle(
                NotificationCompat.BigPictureStyle()
                    .bigPicture(bitmap)
                    .setSummaryText(bodyText)
            )
        } else {
            builder.setStyle(NotificationCompat.BigTextStyle().bigText(bodyText))
        }

        runCatching {
            NotificationManagerCompat.from(context).notify("$deviceId:${alert.pinId}:${alert.alertId}".hashCode(), builder.build())
        }
    }

    fun notifyAgentAlert(
        context: Context,
        title: String,
        subtitle: String,
        body: String,
        timestampMs: Long,
        sessionId: String = ""
    ) {
        ensureChannel(context)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val granted = ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.POST_NOTIFICATIONS
            ) == PackageManager.PERMISSION_GRANTED
            if (!granted) return
        }

        val cleanTitle = title.trim().ifBlank { "Tally Agent" }
        val cleanSubtitle = subtitle.trim()
        val cleanBody = body.trim()
        val collapsedText = cleanSubtitle.ifBlank { cleanBody.lineSequence().firstOrNull().orEmpty() }
        val fullText = buildString {
            if (cleanSubtitle.isNotEmpty() && cleanSubtitle != cleanBody) {
                append(cleanSubtitle)
                if (cleanBody.isNotEmpty()) append("\n\n")
            }
            if (cleanBody.isNotEmpty()) append(cleanBody)
        }.ifBlank { cleanTitle }

        val intent = if (sessionId.isNotBlank()) {
            Intent(
                Intent.ACTION_VIEW,
                Uri.Builder().scheme("tally").authority("agent")
                    .appendQueryParameter("session", sessionId)
                    .build(),
                context,
                MainActivity::class.java
            ).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
                putExtra("agent_session_id", sessionId)
            }
        } else {
            Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
        }
        val notifId = "agent:$timestampMs:${cleanTitle.hashCode()}".hashCode()
        val pendingIntent = PendingIntent.getActivity(
            context,
            notifId,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val builder = NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_launcher_foreground)
            .setContentTitle(cleanTitle)
            .setContentText(collapsedText)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_MESSAGE)
            .setAutoCancel(true)
            .setContentIntent(pendingIntent)
            .setStyle(
                NotificationCompat.BigTextStyle()
                    .setBigContentTitle(cleanTitle)
                    .setSummaryText(cleanSubtitle.ifBlank { null })
                    .bigText(fullText)
            )
        if (cleanSubtitle.isNotEmpty()) {
            builder.setSubText(cleanSubtitle)
        }

        runCatching {
            NotificationManagerCompat.from(context).notify(notifId, builder.build())
        }
    }

    private fun decodeThumbnailBitmap(base64: String?): Bitmap? {
        if (base64.isNullOrBlank()) return null
        return runCatching {
            val raw = Base64.decode(base64, Base64.DEFAULT)
            BitmapFactory.decodeByteArray(raw, 0, raw.size)
        }.getOrNull()
    }
}
