package app.dingpin.remote.core.network

import java.net.InetSocketAddress
import java.net.Socket
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import java.util.Locale
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLSocket
import javax.net.ssl.X509TrustManager

object TofuTlsSocketFactory {
    fun sha256Hex(bytes: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(bytes)
        val sb = StringBuilder(digest.size * 2)
        for (b in digest) {
            sb.append(String.format(Locale.ROOT, "%02x", b.toInt() and 0xFF))
        }
        return sb.toString()
    }

    fun verifyPin(derCertBytes: ByteArray, expectedHex: String): Boolean {
        val cleanExpected = expectedHex.trim().lowercase(Locale.ROOT)
        if (cleanExpected.length != 64) return false
        val expectedBytes = decodeHex(cleanExpected) ?: return false
        val actualBytes = MessageDigest.getInstance("SHA-256").digest(derCertBytes)
        return MessageDigest.isEqual(actualBytes, expectedBytes)
    }

    private fun decodeHex(hex: String): ByteArray? {
        if (hex.length % 2 != 0) return null
        val out = ByteArray(hex.length / 2)
        for (i in out.indices) {
            val hi = Character.digit(hex[i * 2], 16)
            val lo = Character.digit(hex[i * 2 + 1], 16)
            if (hi < 0 || lo < 0) return null
            out[i] = ((hi shl 4) or lo).toByte()
        }
        return out
    }

    fun connectPinnedSocket(
        host: String,
        port: Int,
        expectedFingerprintSha256: String,
        connectTimeoutMs: Int = 2500
    ): SSLSocket {
        val trustManager = TofuTrustManager(expectedFingerprintSha256)
        val sslContext = SSLContext.getInstance("TLS")
        sslContext.init(null, arrayOf(trustManager), SecureRandom())

        val rawSocket = Socket()
        rawSocket.tcpNoDelay = true
        rawSocket.keepAlive = true
        rawSocket.connect(InetSocketAddress(host, port), connectTimeoutMs)

        val sslSocket = sslContext.socketFactory.createSocket(rawSocket, host, port, true) as SSLSocket
        val preferredProtocols = sslSocket.supportedProtocols.filter {
            it == "TLSv1.3" || it == "TLSv1.2"
        }
        if (preferredProtocols.isNotEmpty()) {
            sslSocket.enabledProtocols = preferredProtocols.toTypedArray()
        }
        sslSocket.soTimeout = connectTimeoutMs.coerceAtLeast(3000)
        try {
            sslSocket.startHandshake()
        } catch (t: Throwable) {
            runCatching { sslSocket.close() }
            throw t
        }
        sslSocket.soTimeout = 0
        return sslSocket
    }

    class TofuTrustManager(private val expectedFingerprintHex: String) : X509TrustManager {
        override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) {
            throw CertificateException("Client auth not supported")
        }

        override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
            val leaf = chain?.firstOrNull()
                ?: throw CertificateException("Server presented empty certificate chain")
            val encoded = runCatching { leaf.encoded }.getOrElse {
                throw CertificateException("Unable to read server certificate DER", it)
            }
            if (!verifyPin(encoded, expectedFingerprintHex)) {
                val actual = sha256Hex(encoded).take(16)
                throw CertificateException("Server TLS fingerprint mismatch (got=$actual)")
            }
        }

        override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
    }
}
