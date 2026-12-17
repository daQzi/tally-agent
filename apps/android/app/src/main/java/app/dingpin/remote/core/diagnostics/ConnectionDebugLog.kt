package app.dingpin.remote.core.diagnostics

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import app.dingpin.remote.BuildConfig
import java.time.Instant

internal class ConnectionDebugLog(private val context: Context) {
    private val prefs = context.getSharedPreferences("connection_debug_log", Context.MODE_PRIVATE)
    private val entries = ArrayDeque(prefs.getString("timeline", "").orEmpty().lines().filter(String::isNotEmpty))

    @Synchronized
    fun record(message: String) {
        entries.addLast("${Instant.now()} ${message.take(700)}")
        while (entries.size > 80) entries.removeFirst()
        prefs.edit().putString("timeline", entries.joinToString("\n")).apply()
    }

    fun networkSummary(): String {
        val manager = context.getSystemService(ConnectivityManager::class.java) ?: return "network=unavailable"
        val active = manager.activeNetwork ?: return "network=none"
        val caps = manager.getNetworkCapabilities(active) ?: return "network=unknown"
        val transports = listOf(
            NetworkCapabilities.TRANSPORT_CELLULAR to "cellular",
            NetworkCapabilities.TRANSPORT_WIFI to "wifi",
            NetworkCapabilities.TRANSPORT_ETHERNET to "ethernet",
            NetworkCapabilities.TRANSPORT_VPN to "vpn"
        ).filter { (transport, _) -> caps.hasTransport(transport) }.joinToString("+") { it.second }
        val families = manager.getLinkProperties(active)?.linkAddresses.orEmpty()
        return "network=${transports.ifBlank { "other" }} validated=${caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)} " +
            "ipv4=${families.any { it.address.address.size == 4 }} ipv6=${families.any { it.address.address.size == 16 }}"
    }

    @Synchronized
    fun exportText(): String =
        "Tally ${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE}) Android ${Build.VERSION.RELEASE}\n" +
            networkSummary() + "\n" + entries.joinToString("\n", postfix = "\n")

    companion object {
        private val links = Regex("[a-z][a-z0-9+.-]*://[^\\s，。；）]+", RegexOption.IGNORE_CASE)
        private val identifiers = Regex("(?<![0-9])(?:[0-9]{3}[- ]?){2}[0-9]{3}(?![0-9])|[0-9a-f]{24,}", RegexOption.IGNORE_CASE)
        private val ipv4 = Regex("\\b(?:[0-9]{1,3}\\.){3}[0-9]{1,3}\\b")
        private val ipv6 = Regex("\\[[0-9a-f:%]+]|[0-9a-f:]*:[0-9a-f:]*:[0-9a-f:]+", RegexOption.IGNORE_CASE)
        private val credentials = Regex("(?:pin|token|password|secret)\\s*[:=]\\s*[^\\s,，;；)）]+", RegexOption.IGNORE_CASE)

        fun redact(status: String, target: String, pin: String): String {
            var text = when {
                status.startsWith("connected to host:") -> "connected: host authentication passed"
                status.startsWith("正在查询已信任设备 ") -> "正在查询已信任设备的最新在线地址"
                else -> status
            }
            for (value in listOf(target, pin).filter(String::isNotBlank)) {
                text = text.replace(value, "[已隐藏]")
            }
            return text.replace(links, "[地址]")
                .replace(credentials, "[凭据]")
                .replace(identifiers, "[设备标识]")
                .replace(ipv4, "[IPv4]")
                .replace(ipv6, "[IPv6]")
                .replace("openuu", "Tally", ignoreCase = true)
                .replace('\n', ' ')
                .replace('\r', ' ')
        }
    }
}
