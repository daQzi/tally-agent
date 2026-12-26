package ren.onekb.openuu

import app.dingpin.remote.core.cloud.CloudDeviceItem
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
            val raw = buildList {
                for (i in 0 until arr.length()) {
                    arr.optJSONObject(i)?.let { add(DeviceBookEntry.fromJson(it)) }
                }
            }
            val deduped = deduplicateEntries(raw)
            if (deduped.size != raw.size || deduped != sortEntries(raw)) {
                saveAllInternal(deduped)
            } else {
                deduped
            }
        } catch (_: Throwable) {
            emptyList()
        }
    }

    fun saveAll(entries: List<DeviceBookEntry>): List<DeviceBookEntry> = synchronized(lock) {
        saveAllInternal(deduplicateEntries(entries))
    }

    private fun saveAllInternal(entries: List<DeviceBookEntry>): List<DeviceBookEntry> {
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
        return sorted
    }

    fun upsert(entry: DeviceBookEntry): List<DeviceBookEntry> = synchronized(lock) {
        saveAll(mergeEntry(loadAll(), entry))
    }

    internal fun deduplicateEntries(entries: List<DeviceBookEntry>): List<DeviceBookEntry> {
        val acc = mutableListOf<DeviceBookEntry>()
        for (raw in entries) {
            val cleaned = normalizeEntry(raw)
            val idx = acc.indexOfFirst { it.matches(cleaned) }
            if (idx >= 0) {
                acc[idx] = combineEntries(acc[idx], cleaned)
            } else {
                acc.add(cleaned)
            }
        }
        return sortEntries(acc)
    }

    private fun normalizeEntry(entry: DeviceBookEntry): DeviceBookEntry {
        val cleanTarget = sanitizeTargetForUse(entry.target)
        val cleanCode = entry.deviceCode.filter { it.isDigit() }.takeIf { it.length == 9 }
            ?: extractNineDigitCode(cleanTarget)
        val cleanEndpoint = entry.endpointId.trim().lowercase().takeIf(::isHexEndpointId)
            ?: cleanTarget.lowercase().takeIf(::isHexEndpointId)
            ?: ""
        val cleanCloudHostId = entry.cloudHostId.trim().ifBlank {
            entry.remoteDeviceId.trim().takeIf { it.startsWith("hst_") }.orEmpty()
        }
        val cleanRemoteId = entry.remoteDeviceId.trim().takeUnless(::isCloudRecordId).orEmpty()
        return entry.copy(
            id = entry.id.ifBlank { UUID.randomUUID().toString() },
            alias = entry.alias.trim().ifBlank { cleanTarget },
            target = cleanTarget,
            deviceCode = cleanCode,
            endpointId = cleanEndpoint,
            cloudHostId = cleanCloudHostId,
            remoteDeviceId = cleanRemoteId
        )
    }

    private fun combineEntries(existing: DeviceBookEntry, incoming: DeviceBookEntry): DeviceBookEntry {
        val prev = normalizeEntry(existing)
        val next = normalizeEntry(incoming)
        val chosenAlias = when {
            !isPlaceholderAlias(prev.alias) -> prev.alias
            !isPlaceholderAlias(next.alias) -> next.alias
            else -> prev.alias.ifBlank { next.alias }
        }
        val mergedCode = next.deviceCode.ifBlank { prev.deviceCode }
        val mergedEndpoint = next.endpointId.ifBlank { prev.endpointId }
        val mergedCloudHostId = next.cloudHostId.ifBlank { prev.cloudHostId }
        val mergedRemoteId = next.remoteDeviceId.ifBlank { prev.remoteDeviceId }
        val prevIsRawLanIp = isRawLanIp(prev.target)
        val nextIsRawLanIp = isRawLanIp(next.target)
        val mergedTarget = when {
            next.target.isNotBlank() && !nextIsRawLanIp -> next.target
            prev.target.isNotBlank() && !prevIsRawLanIp -> prev.target
            mergedCode.length == 9 -> mergedCode
            mergedEndpoint.length == 64 -> mergedEndpoint
            else -> next.target.ifBlank { prev.target }
        }
        return next.copy(
            id = prev.id,
            alias = chosenAlias,
            target = mergedTarget,
            savedPin = next.savedPin.ifBlank { prev.savedPin },
            favorite = prev.favorite || next.favorite,
            notes = prev.notes.ifBlank { next.notes },
            deviceCode = mergedCode,
            remoteDeviceId = mergedRemoteId,
            endpointId = mergedEndpoint,
            cloudHostId = mergedCloudHostId,
            tailscaleAddress = next.tailscaleAddress.ifBlank { prev.tailscaleAddress },
            lanAddress = next.lanAddress.ifBlank { prev.lanAddress },
            certFingerprint = next.certFingerprint.ifBlank { prev.certFingerprint },
            wolMacAddress = next.wolMacAddress.ifBlank { prev.wolMacAddress },
            dingPinAvailable = prev.dingPinAvailable || next.dingPinAvailable,
            lastConnectedMs = maxOf(prev.lastConnectedMs, next.lastConnectedMs)
        )
    }

    internal fun mergeEntry(entries: List<DeviceBookEntry>, entry: DeviceBookEntry): List<DeviceBookEntry> {
        val normalized = normalizeEntry(entry)
        val current = deduplicateEntries(entries).toMutableList()
        val idx = current.indexOfFirst { it.matches(normalized) }
        if (idx >= 0) {
            current[idx] = combineEntries(current[idx], normalized)
        } else {
            current.add(normalized)
        }
        return deduplicateEntries(current)
    }

    private fun DeviceBookEntry.matches(other: DeviceBookEntry): Boolean {
        if (id.isNotBlank() && id == other.id) return true
        if (cloudHostId.isNotBlank() && cloudHostId == other.cloudHostId) return true
        val myEp = endpointId.lowercase().takeIf(::isHexEndpointId)
            ?: target.trim().lowercase().takeIf(::isHexEndpointId)
        val otherEp = other.endpointId.lowercase().takeIf(::isHexEndpointId)
            ?: other.target.trim().lowercase().takeIf(::isHexEndpointId)
        if (myEp != null && otherEp != null && myEp == otherEp) return true
        val myCode = deviceCode.filter { it.isDigit() }
        val otherCode = other.deviceCode.filter { it.isDigit() }
        if (myCode.length == 9 && otherCode.length == 9 && myCode == otherCode) return true
        if (remoteDeviceId.isNotBlank() && other.remoteDeviceId.isNotBlank() &&
            remoteDeviceId == other.remoteDeviceId
        ) return true
        val myTarget = sanitizeTargetForUse(target)
        val otherTarget = sanitizeTargetForUse(other.target)
        return myTarget.isNotBlank() && myTarget == otherTarget && port == other.port
    }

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

    fun syncFromTrustedPeers(
        trustedPeers: List<TrustedPeer>,
        allowCreateNew: Boolean = true
    ): List<DeviceBookEntry> = synchronized(lock) {
        val current = loadAll()
        val merged = mergeTrustedPeers(current, trustedPeers, allowCreateNew)
        if (merged != current) saveAll(merged) else merged
    }

    internal fun mergeTrustedPeers(
        entries: List<DeviceBookEntry>,
        trustedPeers: List<TrustedPeer>,
        allowCreateNew: Boolean = true
    ): List<DeviceBookEntry> {
        val current = deduplicateEntries(entries).toMutableList()
        for (tp in trustedPeers) {
            val normCode = tp.deviceCode.filter { it.isDigit() }
            val normEp = tp.endpointId.trim().lowercase().takeIf(::isHexEndpointId).orEmpty()
            val idx = current.indexOfFirst { d ->
                (tp.deviceId.isNotBlank() && d.remoteDeviceId == tp.deviceId) ||
                    (normEp.length == 64 && (d.endpointId.equals(normEp, ignoreCase = true) ||
                        d.target.equals(normEp, ignoreCase = true))) ||
                    (normCode.length == 9 && d.deviceCode == normCode) ||
                    (tp.lastTicket.isNotBlank() && d.target == tp.lastTicket)
            }
            if (idx >= 0) {
                var item = current[idx]
                if (tp.deviceName.isNotBlank() && !isPlaceholderAlias(tp.deviceName) && isPlaceholderAlias(item.alias)) {
                    item = item.copy(alias = tp.deviceName)
                }
                if (item.remoteDeviceId.isBlank() && tp.deviceId.isNotBlank() && !isCloudRecordId(tp.deviceId)) {
                    item = item.copy(remoteDeviceId = tp.deviceId)
                }
                if (item.endpointId.isBlank() && normEp.length == 64) {
                    item = item.copy(endpointId = normEp)
                }
                if (item.deviceCode.isBlank() && normCode.length == 9) {
                    item = item.copy(deviceCode = normCode)
                }
                if (item.certFingerprint.isBlank() && tp.certFingerprint.isNotBlank()) {
                    item = item.copy(certFingerprint = tp.certFingerprint)
                }
                if (item.tailscaleAddress.isBlank() && tp.lastTailscaleIp.isNotBlank()) {
                    item = item.copy(tailscaleAddress = tp.lastTailscaleIp)
                }
                if (tp.lastConnectedMs > item.lastConnectedMs) {
                    item = item.copy(lastConnectedMs = tp.lastConnectedMs)
                }
                current[idx] = item
            } else if (allowCreateNew) {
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
                            remoteDeviceId = tp.deviceId.takeUnless(::isCloudRecordId).orEmpty(),
                            deviceCode = normCode,
                            connectionMode = if (looksLikeTailscaleAddress(target)) ConnectionMode.TAILSCALE else ConnectionMode.DINGPIN,
                            dingPinAvailable = !looksLikeTailscaleAddress(target),
                            tailscaleAddress = tp.lastTailscaleIp,
                            certFingerprint = tp.certFingerprint,
                            endpointId = normEp,
                            lastConnectedMs = tp.lastConnectedMs
                        )
                    )
                }
            }
        }
        return deduplicateEntries(current)
    }

    fun syncFromCloudDevices(cloudDevices: List<CloudDeviceItem>): List<DeviceBookEntry> =
        syncFromCloudDevicesReconciled(cloudDevices, reconcileRemovals = false).first

    /**
     * Synchronizes Zone 1 ("My Bound Devices") from `tally-cloud`.
     * When `reconcileRemovals == true`, cloud is authoritative: unbound or replaced hosts are pruned
     * locally and their Rust `remoteDeviceId` values are returned for `nativeRemoveTrustedPeer` cleanup.
     */
    fun syncFromCloudDevicesReconciled(
        cloudDevices: List<CloudDeviceItem>,
        reconcileRemovals: Boolean
    ): Pair<List<DeviceBookEntry>, List<String>> = synchronized(lock) {
        val current = loadAll()
        val (merged, removedPeerIds) = mergeCloudDevicesReconciled(current, cloudDevices, reconcileRemovals)
        val saved = if (merged != current) saveAll(merged) else merged
        saved to removedPeerIds
    }

    internal fun mergeCloudDevices(
        entries: List<DeviceBookEntry>,
        cloudDevices: List<CloudDeviceItem>
    ): List<DeviceBookEntry> = mergeCloudDevicesReconciled(entries, cloudDevices, reconcileRemovals = false).first

    internal fun mergeCloudDevicesReconciled(
        entries: List<DeviceBookEntry>,
        cloudDevices: List<CloudDeviceItem>,
        reconcileRemovals: Boolean
    ): Pair<List<DeviceBookEntry>, List<String>> {
        val current = deduplicateEntries(entries).toMutableList()
        val matchedIds = mutableSetOf<String>()

        for (dev in cloudDevices) {
            if (!dev.deviceRole.equals("host", ignoreCase = true)) continue
            val codeDigits = dev.deviceCode.filter { it.isDigit() }.takeIf { it.length == 9 }.orEmpty()
            val cleanEp = dev.endpointId.trim().lowercase().takeIf(::isHexEndpointId).orEmpty()
            val cleanHostId = dev.hostId.trim()
            val primary = when {
                codeDigits.length == 9 -> codeDigits
                cleanEp.length == 64 -> cleanEp
                dev.tailscaleIp.isNotBlank() -> dev.tailscaleIp
                else -> dev.lanHint
            }
            if (primary.isBlank()) continue

            val idx = current.indexOfFirst { d ->
                (cleanHostId.isNotBlank() && d.cloudHostId == cleanHostId) ||
                    (cleanEp.length == 64 && (d.endpointId.equals(cleanEp, ignoreCase = true) ||
                        d.target.equals(cleanEp, ignoreCase = true))) ||
                    (codeDigits.length == 9 && d.deviceCode == codeDigits) ||
                    (dev.deviceId.isNotBlank() && d.remoteDeviceId == dev.deviceId)
            }
            if (idx >= 0) {
                var item = current[idx]
                if (cleanHostId.isNotBlank()) {
                    item = item.copy(cloudHostId = cleanHostId)
                }
                if (cleanEp.length == 64) {
                    item = item.copy(endpointId = cleanEp)
                }
                // Never leave tally-cloud's host_device_id (`dev_...`) inside Rust `remoteDeviceId`.
                if (isCloudRecordId(item.remoteDeviceId)) {
                    item = item.copy(remoteDeviceId = "")
                }
                if (codeDigits.length == 9 && item.deviceCode != codeDigits) {
                    val targetWasCodeOrLanOrBlank = item.target.isBlank() ||
                        isRawLanIp(item.target) ||
                        extractNineDigitCode(item.target).length == 9 ||
                        isHexEndpointId(item.target.trim())
                    item = item.copy(
                        deviceCode = codeDigits,
                        target = if (targetWasCodeOrLanOrBlank) codeDigits else item.target,
                        dingPinAvailable = true
                    )
                }
                if ((isRawLanIp(item.target) || item.target.isBlank()) && (codeDigits.length == 9 || cleanEp.length == 64)) {
                    item = item.copy(target = primary, dingPinAvailable = true)
                }
                if (isPlaceholderAlias(item.alias) && dev.deviceName.isNotBlank() && !isPlaceholderAlias(dev.deviceName)) {
                    item = item.copy(alias = dev.deviceName.trim())
                }
                if (dev.tailscaleIp.isNotBlank()) {
                    item = item.copy(tailscaleAddress = dev.tailscaleIp)
                }
                if (dev.lanHint.isNotBlank()) {
                    item = item.copy(lanAddress = dev.lanHint)
                }
                current[idx] = item
                matchedIds.add(item.id)
            } else {
                val isTailscaleOnly = looksLikeTailscaleAddress(primary)
                val created = DeviceBookEntry(
                    id = UUID.randomUUID().toString(),
                    alias = dev.deviceName.trim().ifBlank { primary },
                    target = primary,
                    port = OpenUUConstants.DEFAULT_PORT,
                    savedPin = "",
                    favorite = false,
                    notes = "",
                    remoteDeviceId = "",
                    deviceCode = codeDigits,
                    connectionMode = if (isTailscaleOnly) ConnectionMode.TAILSCALE else ConnectionMode.DINGPIN,
                    dingPinAvailable = !isTailscaleOnly,
                    tailscaleAddress = dev.tailscaleIp,
                    lanAddress = dev.lanHint,
                    endpointId = cleanEp,
                    cloudHostId = cleanHostId,
                    lastConnectedMs = dev.lastSeenMs.coerceAtLeast(0L)
                )
                current.add(created)
                matchedIds.add(created.id)
            }
        }

        val removedPeerIds = mutableListOf<String>()
        val finalList = if (reconcileRemovals) {
            val kept = mutableListOf<DeviceBookEntry>()
            for (item in current) {
                if (item.id in matchedIds) {
                    kept.add(item)
                } else if (item.remoteDeviceId.isNotBlank() && !isCloudRecordId(item.remoteDeviceId)) {
                    removedPeerIds.add(item.remoteDeviceId)
                }
            }
            deduplicateEntries(kept)
        } else {
            deduplicateEntries(current)
        }
        return finalList to removedPeerIds
    }

    private fun isRawLanIp(target: String): Boolean = Companion.isRawLanIp(target)

    private fun isPlaceholderAlias(alias: String): Boolean {
        val trimmed = alias.trim()
        if (trimmed.isEmpty()) return true
        val lower = trimmed.lowercase()
        if (lower in LEGACY_PLACEHOLDER_ALIASES) return true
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
        private val LEGACY_PLACEHOLDER_ALIASES = setOf(
            "dingpin-mac",
            "dingpin-pc",
            "tally-mac",
            "tally-pc",
            "openuu-mac",
            "openuu-pc"
        )

        fun isRawLanIp(target: String): Boolean {
            val clean = target.trim()
            return Regex("""^\d{1,3}(\.\d{1,3}){3}(:\d+)?$""").matches(clean) && !looksLikeTailscaleAddress(clean)
        }

        fun isHexEndpointId(raw: String): Boolean {
            val clean = raw.trim()
            return clean.length == 64 && clean.all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' }
        }

        fun isCloudRecordId(raw: String): Boolean {
            val clean = raw.trim()
            return clean.startsWith("dev_") || clean.startsWith("hst_")
        }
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
