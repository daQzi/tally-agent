package app.dingpin.remote

import app.dingpin.remote.core.media.GopReplayBuffer
import app.dingpin.remote.core.media.HardwareH264Decoder
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class HardwareH264DecoderTest {
    @Test
    fun extractSpsAndPpsSupports4ByteAnd3ByteAnnexBStartCodes() {
        val sample4Byte = byteArrayOf(
            0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0x00, 0x1E,
            0x00, 0x00, 0x00, 0x01, 0x68, 0xCE.toByte(), 0x3C, 0x80.toByte(),
            0x00, 0x00, 0x00, 0x01, 0x65, 0x88.toByte(), 0x84.toByte()
        )
        val parsed4 = HardwareH264Decoder.extractSpsAndPps(sample4Byte)
        assertNotNull(parsed4)
        assertArrayEquals(byteArrayOf(0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0x00, 0x1E), parsed4!!.spsWithStartCode)
        assertArrayEquals(byteArrayOf(0x00, 0x00, 0x00, 0x01, 0x68, 0xCE.toByte(), 0x3C, 0x80.toByte()), parsed4.ppsWithStartCode)

        val sample3Byte = byteArrayOf(
            0x00, 0x00, 0x01, 0x67, 0x64, 0x00, 0x28,
            0x00, 0x00, 0x01, 0x68, 0xEE.toByte(), 0x3C, 0xB0.toByte()
        )
        val parsed3 = HardwareH264Decoder.extractSpsAndPps(sample3Byte)
        assertNotNull(parsed3)
        // Always normalized to 4-byte Annex-B headers for MediaCodec csd-0 / csd-1
        assertArrayEquals(byteArrayOf(0x00, 0x00, 0x00, 0x01, 0x67, 0x64, 0x00, 0x28), parsed3!!.spsWithStartCode)
        assertArrayEquals(byteArrayOf(0x00, 0x00, 0x00, 0x01, 0x68, 0xEE.toByte(), 0x3C, 0xB0.toByte()), parsed3.ppsWithStartCode)
    }

    @Test
    fun gopReplayBufferHandlesSoleIdrBumpAndGopLifecycle() {
        val gop = GopReplayBuffer(maxFrames = 16)

        // Ignores leading P-frames before any IDR arrives
        gop.record(isKeyframe = false, ptsUs = 100L, data = byteArrayOf(0x41, 0x01))
        assertTrue(gop.snapshotForReplay().isEmpty())
        assertNull(gop.soleIdrForBump())

        // Sole IDR is eligible for DPB flush bump
        val idr1 = byteArrayOf(0x65, 0x11, 0x22)
        gop.record(isKeyframe = true, ptsUs = 1_000L, data = idr1)
        val bump1 = gop.soleIdrForBump()
        assertNotNull(bump1)
        assertEquals(1_000L, bump1!!.ptsUs)
        assertArrayEquals(idr1, bump1.data)

        // Once a P-frame arrives, sole-IDR bump disables immediately
        gop.record(isKeyframe = false, ptsUs = 2_000L, data = byteArrayOf(0x41, 0x02))
        assertNull(gop.soleIdrForBump())
        assertEquals(2, gop.snapshotForReplay().size)

        // Recording many P-frames caps cleanly at maxFrames = 16 while preserving the leading IDR
        for (i in 2..25) {
            gop.record(isKeyframe = false, ptsUs = (i * 1_000L), data = byteArrayOf(0x41, i.toByte()))
        }
        val capped = gop.snapshotForReplay()
        assertEquals(16, capped.size)
        assertTrue(capped.first().isKeyframe)
        assertArrayEquals(idr1, capped.first().data)

        // A new IDR clears the old GOP and re-arms soleIdrForBump
        val idr2 = byteArrayOf(0x65, 0x33, 0x44)
        gop.record(isKeyframe = true, ptsUs = 50_000L, data = idr2)
        val bump2 = gop.soleIdrForBump()
        assertNotNull(bump2)
        assertEquals(50_000L, bump2!!.ptsUs)
        assertArrayEquals(idr2, bump2.data)
    }
}
