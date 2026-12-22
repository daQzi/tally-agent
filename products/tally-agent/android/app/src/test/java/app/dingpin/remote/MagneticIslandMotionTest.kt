package app.dingpin.remote

import androidx.compose.ui.geometry.Offset
import app.dingpin.remote.ui.components.MagneticIslandMotion
import org.junit.Assert.*
import org.junit.Test

class MagneticIslandMotionTest {
    @Test fun dragAndReleaseMatchStringersAtBothRefreshRates() {
        // Reference stepModel + avatarState: 390 × 844, center 420, contact (322,472).
        for (hz in listOf(60, 120)) {
            val m = MagneticIslandMotion(5, reduced = false)
            m.center = 420f
            m.dragging = true
            m.contact = Offset(322f, 472f)
            val index = m.nearest(m.contact.y)
            assertEquals(3, index)
            fun run(frames: Int) = repeat(frames * hz / 60) { m.advance(1f / hz) }
            fun icon() = m.icon(index, true, 390f, m.profile(390f, 844f), 128f)
            run(12)
            assertEquals(103.628f, m.profile(390f, 844f).width(472f), 0.02f)
            assertEquals(1.42221f, icon().scale, 0.001f)
            run(48)
            m.dragging = false
            m.expanded = true
            run(6)
            assertEquals(196.194f, icon().x, 0.02f)
            assertEquals(388.85f, icon().y, 0.02f)
            assertEquals(0f, m.checkAlpha)
            run(54)
            assertEquals(58f, icon().x, 0.01f)
            assertEquals(361f, icon().y, 0.01f)
            assertEquals(1f, m.checkAlpha)
            m.expanded = false
            run(90)
            assertTrue(m.atRest)
            assertFalse(m.visible)
        }
    }

    @Test fun shortListsClampSelectionAndReducedMotionDoesNotNeedExtraFrames() {
        val m = MagneticIslandMotion(2, reduced = true)
        m.center = 150f
        assertEquals(0, m.nearest(-45f))
        assertEquals(1, m.nearest(400f))
        m.expanded = true
        m.advance(0f)
        assertTrue(m.atRest)
        assertEquals(1f, m.fly)
        m.expanded = false
        m.advance(0f)
        assertFalse(m.visible)
    }
}
