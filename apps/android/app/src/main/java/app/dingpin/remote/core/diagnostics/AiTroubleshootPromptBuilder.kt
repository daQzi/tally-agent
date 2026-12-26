package app.dingpin.remote.core.diagnostics

import android.Manifest
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.PowerManager
import androidx.core.content.ContextCompat
import app.dingpin.remote.core.update.AppUpdater

/**
 * Builds concise, secret-redacted troubleshooting prompts for Android users to paste directly
 * into an AI coding assistant when diagnosing permissions, push, or remote link issues.
 */
object AiTroubleshootPromptBuilder {
    private val redactionRules: List<Pair<Regex, String>> = listOf(
        Regex("""(?i)\b(Bearer\s+)[A-Za-z0-9._\-+/=]{8,}""") to "$1<redacted>",
        Regex("""(?i)\b((?:access_|refresh_|relay_|auth_|session_)?token\s*[=:]\s*)[^\s&'"`,;)\]]+""") to "$1<redacted>",
        Regex("""(?i)\b((?:password|passwd|pwd|pin|secret|apikey|api_key)\s*[=:]\s*)[^\s&'"`,;)\]]+""") to "$1<redacted>",
        Regex("""(?i)(Authorization\s*:\s*)[^\r\n]+""") to "$1<redacted>"
    )

    fun redact(text: String): String {
        var result = text
        for ((regex, replacement) in redactionRules) {
            result = regex.replace(result, replacement)
        }
        return result
    }

    fun buildPrompt(
        platform: String,
        appVersion: String,
        scenario: String,
        error: String = "",
        statusLines: List<String> = emptyList(),
        docsUrl: String = "https://github.com/daQzi/tally-agent#readme"
    ): String {
        val cleanScenario = redact(scenario.trim()).ifEmpty { "常规运行" }
        val cleanError = redact(error.trim())
        val cleanStatus = statusLines
            .map { redact(it.trim()) }
            .filter { it.isNotEmpty() }

        return buildString {
            appendLine("请帮我排查 Tally Agent (Android) 遇到的以下问题（已自动脱敏）：")
            appendLine("平台: ${redact(platform)}")
            appendLine("版本: ${redact(appVersion)}")
            appendLine("场景: $cleanScenario")
            if (cleanError.isNotEmpty()) {
                appendLine("现象/错误: $cleanError")
            }
            if (cleanStatus.isNotEmpty()) {
                appendLine("运行状态:")
                cleanStatus.forEach { appendLine("- $it") }
            }
            if (docsUrl.isNotEmpty()) {
                append("参考文档: $docsUrl")
            }
        }
    }

    fun copyToClipboard(
        context: Context,
        scenario: String,
        error: String = "",
        extraStatusLines: List<String> = emptyList()
    ): String {
        val notifGranted = Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
            ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
        val micGranted = ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
        val cameraGranted = ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
        val pm = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
        val ignoringBatteryOpt = pm?.isIgnoringBatteryOptimizations(context.packageName) ?: false

        val lines = buildList {
            add("权限: 通知=$notifGranted, 麦克风=$micGranted, 相机=$cameraGranted, 忽略电池优化=$ignoringBatteryOpt")
            addAll(extraStatusLines)
        }
        val prompt = buildPrompt(
            platform = "Android ${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT}, ${Build.MANUFACTURER} ${Build.MODEL})",
            appVersion = "Tally Agent v${AppUpdater.currentVersion()}",
            scenario = scenario,
            error = error,
            statusLines = lines
        )
        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
        cm?.setPrimaryClip(ClipData.newPlainText("Tally AI Troubleshoot", prompt))
        return prompt
    }
}
