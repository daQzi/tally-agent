package app.dingpin.remote.core.notify

import android.Manifest
import android.app.NotificationManager
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.PowerManager
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import java.util.Locale

enum class OemBrand {
    XIAOMI,
    HUAWEI_HONOR,
    OPPO_ONEPLUS,
    VIVO_IQOO,
    SAMSUNG,
    GENERIC
}

data class OemKeepAliveGuide(
    val brandName: String,
    val steps: List<String>
)

data class AlertDisplayText(
    val title: String,
    val subtitle: String,
    val body: String
)

data class PushHealthSnapshot(
    val systemNotificationsEnabled: Boolean,
    val postPermissionGranted: Boolean,
    val alertChannelEnabled: Boolean,
    val alertChannelHighPriority: Boolean,
    val ignoringBatteryOptimizations: Boolean,
    val guardServiceEnabled: Boolean,
    val loggedIn: Boolean,
    val oemGuide: OemKeepAliveGuide
) {
    val notificationsReady: Boolean
        get() = systemNotificationsEnabled && postPermissionGranted

    val channelReady: Boolean
        get() = alertChannelEnabled && alertChannelHighPriority

    val guardReady: Boolean
        get() = guardServiceEnabled && loggedIn

    val readyCount: Int
        get() = listOf(notificationsReady, channelReady, ignoringBatteryOptimizations, guardReady).count { it }

    val totalChecks: Int
        get() = 4
}

object PushDeliveryDiagnostics {
    fun detectOemBrand(
        manufacturer: String = Build.MANUFACTURER.orEmpty(),
        brand: String = Build.BRAND.orEmpty()
    ): OemBrand {
        val hay = "$manufacturer $brand".lowercase(Locale.ROOT)
        return when {
            hay.contains("xiaomi") || hay.contains("redmi") || hay.contains("poco") || hay.contains("blackshark") ->
                OemBrand.XIAOMI
            hay.contains("huawei") || hay.contains("honor") ->
                OemBrand.HUAWEI_HONOR
            hay.contains("oppo") || hay.contains("oneplus") || hay.contains("realme") ->
                OemBrand.OPPO_ONEPLUS
            hay.contains("vivo") || hay.contains("iqoo") ->
                OemBrand.VIVO_IQOO
            hay.contains("samsung") ->
                OemBrand.SAMSUNG
            else -> OemBrand.GENERIC
        }
    }

    fun guideFor(brand: OemBrand): OemKeepAliveGuide = when (brand) {
        OemBrand.XIAOMI -> OemKeepAliveGuide(
            brandName = "小米 / Redmi / HyperOS",
            steps = listOf(
                "应用信息 → 省电策略 → 改为「无限制」",
                "应用信息 → 自启动 → 开启「允许自启动」",
                "通知管理 →「盯屏与 AI 提醒」→ 开启悬浮通知、锁屏通知与响铃"
            )
        )
        OemBrand.HUAWEI_HONOR -> OemKeepAliveGuide(
            brandName = "华为 / 荣耀（HarmonyOS / MagicOS）",
            steps = listOf(
                "应用启动管理 → 关闭自动管理，手动开启「允许自启动」和「允许后台活动」",
                "电池优化 → 将 Tally Agent 设为「不允许优化」",
                "通知管理 →「盯屏与 AI 提醒」→ 开启横幅与锁屏通知"
            )
        )
        OemBrand.OPPO_ONEPLUS -> OemKeepAliveGuide(
            brandName = "OPPO / 一加 / 真我（ColorOS）",
            steps = listOf(
                "应用信息 → 耗电管理 → 开启「允许完全后台行为」与「允许应用自启动」",
                "最近任务界面下拉 Tally Agent 卡片锁定，避免一键清理",
                "通知管理 →「盯屏与 AI 提醒」→ 开启横幅与锁屏显示"
            )
        )
        OemBrand.VIVO_IQOO -> OemKeepAliveGuide(
            brandName = "vivo / iQOO（OriginOS）",
            steps = listOf(
                "应用信息 → 耗电管理 → 选为「允许后台高耗电」",
                "权限管理 → 开启「自启动」与「关联启动」",
                "通知管理 →「盯屏与 AI 提醒」→ 开启顶部预览与锁屏通知"
            )
        )
        OemBrand.SAMSUNG -> OemKeepAliveGuide(
            brandName = "三星（One UI）",
            steps = listOf(
                "应用信息 → 电池 → 设为「不受限制」",
                "电池 → 后台使用限制 → 将 Tally Agent 加入「从不休眠的应用」",
                "通知类别 → 确认「盯屏与 AI 提醒」未设为静音"
            )
        )
        OemBrand.GENERIC -> OemKeepAliveGuide(
            brandName = "Android 通用建议",
            steps = listOf(
                "电池设置中将 Tally Agent 设为「不受限制 / 忽略电池优化」",
                "系统通知中确认「盯屏与 AI 提醒」通道为重要/高优先级（非静音折叠）",
                "需要长时间离席监听任务时，可开启下方「锁屏加强接收（1 小时）」"
            )
        )
    }

    fun formatAlertText(
        title: String,
        subtitle: String,
        body: String,
        hideDetails: Boolean
    ): AlertDisplayText {
        if (hideDetails) {
            return AlertDisplayText(
                title = "Tally Agent",
                subtitle = "有新的编程助手动态",
                body = "已隐藏详细内容，请解锁后打开 Tally 查看"
            )
        }
        val cleanTitle = title.trim().ifBlank { "Tally Agent" }
        val cleanSubtitle = subtitle.trim()
        val cleanBody = body.trim()
        return AlertDisplayText(
            title = cleanTitle,
            subtitle = cleanSubtitle,
            body = cleanBody.ifBlank { cleanSubtitle }
        )
    }

    fun inspect(
        context: Context,
        guardServiceEnabled: Boolean,
        loggedIn: Boolean
    ): PushHealthSnapshot {
        WatchAlertNotifier.ensureChannel(context)
        val systemNotifEnabled = NotificationManagerCompat.from(context).areNotificationsEnabled()
        val postGranted = Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
            ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.POST_NOTIFICATIONS
            ) == PackageManager.PERMISSION_GRANTED
        val (channelEnabled, channelHigh) = WatchAlertNotifier.inspectAlertChannel(context)
        val pm = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
        val ignoringBattery = pm?.isIgnoringBatteryOptimizations(context.packageName) ?: true
        val guide = guideFor(detectOemBrand())
        return PushHealthSnapshot(
            systemNotificationsEnabled = systemNotifEnabled,
            postPermissionGranted = postGranted,
            alertChannelEnabled = channelEnabled,
            alertChannelHighPriority = channelHigh,
            ignoringBatteryOptimizations = ignoringBattery,
            guardServiceEnabled = guardServiceEnabled,
            loggedIn = loggedIn,
            oemGuide = guide
        )
    }
}
