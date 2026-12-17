package ren.onekb.openuu

import org.json.JSONArray
import java.io.File
import java.util.UUID

class DeviceBookRepository(filesDir: File) {
    private val file = File(filesDir, "device_book.json")
    private val lock = Any()

    fun loadAll(): List<DeviceBookEntry> = synchronized(lock) {
        if (!file.exists()) return emptyList()
        return try {
            val arr = JSONArray(file.readText(Charsets.UTF_8))
            val list = buildList {
                for (i in 0 until arr.length()) {
                    arr.optJSONObject(i)?.let { add(DeviceBookEntry.fromJson(it)) }
                }
            }
            sortEntries(list)
        } catch (_: Throwable) {
            emptyList()
        }
    }

    fun saveAll(entries: List<DeviceBookEntry>): List<DeviceBookEntry> = synchronized(lock) {
        val sorted = sortEntries(entries)
        try {
            file.parentFile?.mkdirs()
            val arr = JSONArray()
            sorted.forEach { arr.put(it.toJson()) }
            val tmp = File(file.parentFile, "${file.name}.tmp")
            tmp.writeText(arr.toString(2), Charsets.UTF_8)
            if (!tmp.renameTo(file)) {
                file.writeText(arr.toString(2), Charsets.UTF_8)
                tmp.delete()
            }
        } catch (_: Throwable) {
            // Ignore disk write failure on read-only storage
        }
        sorted
    }

    fun upsert(entry: DeviceBookEntry): List<DeviceBookEntry> = synchronized(lock) {
        saveAll(mergeEntry(loadAll(), entry))
    }

    internal fun mergeEntry(entries: List<DeviceBookEntry>, entry: DeviceBookEntry): List<DeviceBookEntry> {
        val cleanTarget = sanitizeTargetForUse(entry.target)
        val normalized = entry.copy(
            id = entry.id.ifBlank { UUID.randomUUID().toString() },
            alias = entry.alias.trim().ifBlank { cleanTarget },
            target = cleanTarget,
            deviceCode = entry.deviceCode.ifBlank { extractNineDigitCode(cleanTarget) }
        )
        val current = entries.toMutableList()
        val idx = current.indexOfFirst { it.matches(normalized) }
        if (idx >= 0) {
            val prev = current[idx]
            current[idx] = normalized.copy(
                id = prev.id,
                alias = prev.alias.takeUnless(::isPlaceholderAlias) ?: normalized.alias,
                savedPin = normalized.savedPin.ifBlank { prev.savedPin },
                favorite = prev.favorite,
                notes = prev.notes,
                deviceCode = normalized.deviceCode.ifBlank { prev.deviceCode },
                remoteDeviceId = normalized.remoteDeviceId.ifBlank { prev.remoteDeviceId },
                lastConnectedMs = maxOf(prev.lastConnectedMs, normalized.lastConnectedMs)
            )
        } else {
            current.add(normalized)
        }
        return current
    }

    private fun DeviceBookEntry.matches(other: DeviceBookEntry): Boolean =
        id == other.id ||
            (remoteDeviceId.isNotBlank() && remoteDeviceId == other.remoteDeviceId) ||
            (deviceCode.isNotBlank() && deviceCode == other.deviceCode &&
                (remoteDeviceId.isBlank() || other.remoteDeviceId.isBlank())) ||
            (target.isNotBlank() && sanitizeTargetForUse(target) == other.target && port == other.port &&
                (remoteDeviceId.isBlank() || other.remoteDeviceId.isBlank()))

    fun delete(id: String): List<DeviceBookEntry> = synchronized(lock) {
        saveAll(loadAll().filterNot { it.id == id })
    }

    fun toggleFavorite(id: String): List<DeviceBookEntry> = synchronized(lock) {
        val updated = loadAll().map {
            if (it.id == id) it.copy(favorite = !it.favorite) else it
        }
        saveAll(updated)
    }

    fun updateAliasIfPlaceholder(id: String, remoteName: String): List<DeviceBookEntry> = synchronized(lock) {
        val cleanName = remoteName.trim()
        if (cleanName.isEmpty() || isPlaceholderAlias(cleanName)) return loadAll()
        val current = loadAll().toMutableList()
        var changed = false
        for (i in current.indices) {
            if (current[i].id == id && isPlaceholderAlias(current[i].alias)) {
                current[i] = current[i].copy(alias = cleanName)
                changed = true
            }
        }
        if (changed) saveAll(current) else sortEntries(current)
    }

    fun syncFromTrustedPeers(trustedPeers: List<TrustedPeer>): List<DeviceBookEntry> = synchronized(lock) {
        val current = loadAll().toMutableList()
        var changed = false
        for (tp in trustedPeers) {
            val normCode = tp.deviceCode.filter { it.isDigit() }
            val idx = current.indexOfFirst { d ->
                (tp.deviceId.isNotBlank() && d.remoteDeviceId == tp.deviceId) ||
                    (normCode.length == 9 && d.deviceCode == normCode) ||
                    (tp.lastTicket.isNotBlank() && d.target == tp.lastTicket)
            }
            if (idx >= 0) {
                var item = current[idx]
                if (tp.deviceName.isNotBlank() && !isPlaceholderAlias(tp.deviceName) && isPlaceholderAlias(item.alias)) {
                    item = item.copy(alias = tp.deviceName)
                    changed = true
                }
                if (item.remoteDeviceId.isBlank() && tp.deviceId.isNotBlank()) {
                    item = item.copy(remoteDeviceId = tp.deviceId)
                    changed = true
                }
                if (item.deviceCode.isBlank() && normCode.length == 9) {
                    item = item.copy(deviceCode = normCode)
                    changed = true
                }
                if (item.tailscaleAddress.isBlank() && tp.lastTailscaleIp.isNotBlank()) {
                    item = item.copy(tailscaleAddress = tp.lastTailscaleIp)
                    changed = true
                }
                if (tp.lastConnectedMs > item.lastConnectedMs) {
                    item = item.copy(lastConnectedMs = tp.lastConnectedMs)
                    changed = true
                }
                current[idx] = item
            } else {
                val target = tp.connectTarget
                if (target.isNotBlank()) {
                    current.add(
                        DeviceBookEntry(
                            id = UUID.randomUUID().toString(),
                            alias = tp.deviceName.ifBlank { L10n.t("device.default_mac") },
                            target = target,
                            port = OpenUUConstants.DEFAULT_PORT,
                            savedPin = "",
                            favorite = false,
                            notes = "",
                            remoteDeviceId = tp.deviceId,
                            deviceCode = normCode,
                            connectionMode = if (looksLikeTailscaleAddress(target)) ConnectionMode.TAILSCALE else ConnectionMode.DINGPIN,
                            dingPinAvailable = !looksLikeTailscaleAddress(target),
                            tailscaleAddress = tp.lastTailscaleIp,
                            lastConnectedMs = tp.lastConnectedMs
                        )
                    )
                    changed = true
                }
            }
        }
        if (changed) saveAll(current) else sortEntries(current)
    }

    private fun isPlaceholderAlias(alias: String): Boolean {
        val trimmed = alias.trim()
        if (trimmed.isEmpty()) return true
        val noPort = trimmed.substringBefore(':')
        val ipLike = Regex("""^\d{1,3}(\.\d{1,3}){3}$""").matches(noPort)
        val digitsOnly = trimmed.filter { it in '0'..'9' }
        val codeLike = digitsOnly.length == 9 && trimmed.all { (it in '0'..'9') || it.isWhitespace() }
        return ipLike || codeLike
    }

    private fun sortEntries(list: List<DeviceBookEntry>): List<DeviceBookEntry> {
        return list.sortedWith(
            compareByDescending<DeviceBookEntry> { it.favorite }
                .thenByDescending { it.lastConnectedMs }
                .thenBy { it.alias.lowercase() }
        )
    }

    companion object {
        fun isDeviceCodeLike(raw: String): Boolean {
            val clean = raw.trim()
            return clean.isNotEmpty() && clean.all { (it in '0'..'9') || it.isWhitespace() }
        }

        fun formatTargetInput(raw: String): String {
            if (raw.isEmpty()) return ""
            val trimmed = raw.trim()
            if (trimmed.isEmpty()) return ""
            if (trimmed.all { (it in '0'..'9') || it.isWhitespace() }) {
                val digits = trimmed.filter { it in '0'..'9' }
                if (digits.isEmpty()) return ""
                return digits.chunked(3).joinToString(" ")
            }
            if (raw.any { it.isWhitespace() }) {
                return raw.filterNot { it.isWhitespace() }
            }
            return raw
        }

        fun sanitizeTargetForUse(raw: String): String {
            val trimmed = raw.trim()
            if (trimmed.isEmpty()) return ""
            if (trimmed.all { (it in '0'..'9') || it.isWhitespace() || it == '-' }) {
                return trimmed.filter { it in '0'..'9' }
            }
            return trimmed.filterNot { it.isWhitespace() }
        }

        fun extractNineDigitCode(raw: String): String {
            val clean = raw.trim()
            if (clean.all { it.isDigit() || it == ' ' || it == '-' }) {
                val digits = clean.filter { it.isDigit() }
                if (digits.length == 9) return digits
            }
            return ""
        }
    }
}
