package app.dingpin.remote

import app.dingpin.remote.core.media.HardwareH264Decoder
import app.dingpin.remote.core.network.TofuTlsSocketFactory
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TofuPinningTest {
    @Test
    fun verifyPinAcceptsExactSha256AndRejectsTamperedCert() {
        val certBytes = "DingPin-ECDSA-Test-DER".toByteArray()
        val expected = TofuTlsSocketFactory.sha256Hex(certBytes)
        assertEquals(64, expected.length)

        assertTrue(TofuTlsSocketFactory.verifyPin(certBytes, expected))
        assertTrue(TofuTlsSocketFactory.verifyPin(certBytes, expected.uppercase()))
        assertFalse(TofuTlsSocketFactory.verifyPin("tampered".toByteArray(), expected))
        assertFalse(TofuTlsSocketFactory.verifyPin(certBytes, "shorthex"))
    }

    @Test
    fun extractSpsAndPpsParsesFourByteAndThreeByteAnnexB() {
        val annexB = byteArrayOf(
            0x00, 0x00, 0x00, 0x01, 0x67, 0x4D, 0x40, 0x28, // SPS (type 7)
            0x00, 0x00, 0x01, 0x68, 0xEE.toByte(), 0x3C, 0x80.toByte(), // PPS (type 8, 3-byte start)
            0x00, 0x00, 0x00, 0x01, 0x65, 0x88.toByte(), 0x01 // IDR (type 5)
        )

        val params = HardwareH264Decoder.extractSpsAndPps(annexB)
        assertNotNull(params)
        assertArrayEquals(
            byteArrayOf(0x00, 0x00, 0x00, 0x01, 0x67, 0x4D, 0x40, 0x28),
            params!!.spsWithStartCode
        )
        assertArrayEquals(
            byteArrayOf(0x00, 0x00, 0x00, 0x01, 0x68, 0xEE.toByte(), 0x3C, 0x80.toByte()),
            params.ppsWithStartCode
        )
    }
}
