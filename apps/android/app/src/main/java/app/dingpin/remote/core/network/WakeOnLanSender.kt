package app.dingpin.remote.core.network

import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress

/**
 * Standard 102-byte Wake-on-LAN (Magic Packet) builder and UDP broadcast sender.
 */
object WakeOnLanSender {
    fun normalizeMacAddress(raw: String): String? {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return null
        val bytes = when {
            trimmed.contains(':') || trimmed.contains('-') -> {
                val parts = trimmed.split(':', '-')
                if (parts.size != 6) return null
                parts.map { part ->
                    if (part.length != 2) return null
                    part.toIntOrNull(16) ?: return null
                }
            }
            trimmed.length == 12 -> {
                (0 until 6).map { i ->
                    trimmed.substring(i * 2, i * 2 + 2).toIntOrNull(16) ?: return null
                }
            }
            else -> return null
        }
        if (bytes.all { it == 0x00 } || bytes.all { it == 0xFF }) return null
        return bytes.joinToString(":") { "%02X".format(it and 0xFF) }
    }

    fun buildMagicPacket(macAddress: String): ByteArray? {
        val normalized = normalizeMacAddress(macAddress) ?: return null
        val macBytes = normalized.split(':').map { it.toInt(16).toByte() }.toByteArray()
        if (macBytes.size != 6) return null
        val packet = ByteArray(102)
        for (i in 0 until 6) packet[i] = 0xFF.toByte()
        for (rep in 0 until 16) {
            System.arraycopy(macBytes, 0, packet, 6 + rep * 6, 6)
        }
        return packet
    }

    fun directedBroadcastIpv4(lanAddress: String): String? {
        val host = lanAddress.trim().substringBefore(':')
        val parts = host.split('.').mapNotNull { it.toIntOrNull()?.takeIf { n -> n in 0..255 } }
        if (parts.size != 4) return null
        return "${parts[0]}.${parts[1]}.${parts[2]}.255"
    }

    fun sendWakePacket(macAddress: String, lanAddress: String = "", port: Int = 9): Boolean {
        val packet = buildMagicPacket(macAddress) ?: return false
        val targets = linkedSetOf("255.255.255.255")
        directedBroadcastIpv4(lanAddress)?.let { targets.add(it) }
        var sentAny = false
        DatagramSocket().use { socket ->
            socket.broadcast = true
            for (host in targets) {
                runCatching {
                    val addr = InetAddress.getByName(host)
                    socket.send(DatagramPacket(packet, packet.size, addr, port))
                    sentAny = true
                }
            }
        }
        return sentAny
    }
}
