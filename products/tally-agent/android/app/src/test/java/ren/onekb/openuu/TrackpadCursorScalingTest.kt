package ren.onekb.openuu

import androidx.compose.ui.geometry.Offset
import org.junit.Assert.assertEquals
import org.junit.Test

class TrackpadCursorScalingTest {
    @Test
    fun scalesInverselyWithEffectiveZoom() {
        val start = Offset(0.5f, 0.5f)
        val delta = Offset(100f, 50f)

        val at1x = computeTrackpadCursor(start, delta, baseWidth = 1000f, baseHeight = 500f, effectiveScale = 1f)
        val at2x = computeTrackpadCursor(start, delta, baseWidth = 1000f, baseHeight = 500f, effectiveScale = 2f)
        val at4x = computeTrackpadCursor(start, delta, baseWidth = 1000f, baseHeight = 500f, effectiveScale = 4f)

        assertEquals(0.135f, at1x.x - start.x, 1e-5f)
        assertEquals(0.135f, at1x.y - start.y, 1e-5f)
        assertEquals((at1x.x - start.x) / 2f, at2x.x - start.x, 1e-5f)
        assertEquals((at1x.y - start.y) / 2f, at2x.y - start.y, 1e-5f)
        assertEquals((at1x.x - start.x) / 4f, at4x.x - start.x, 1e-5f)
        assertEquals((at1x.y - start.y) / 4f, at4x.y - start.y, 1e-5f)
    }

    @Test
    fun handlesDegenerateScaleAndDimensionsAndClampsToUnitSquare() {
        val clampedHigh = computeTrackpadCursor(
            current = Offset(0.95f, 0.95f),
            delta = Offset(200f, 200f),
            baseWidth = 0f,
            baseHeight = -10f,
            effectiveScale = 0f,
        )
        assertEquals(1f, clampedHigh.x, 1e-5f)
        assertEquals(1f, clampedHigh.y, 1e-5f)

        val clampedLow = computeTrackpadCursor(
            current = Offset(0.05f, 0.05f),
            delta = Offset(-200f, -200f),
            baseWidth = 100f,
            baseHeight = 100f,
            effectiveScale = 0.5f,
        )
        assertEquals(0f, clampedLow.x, 1e-5f)
        assertEquals(0f, clampedLow.y, 1e-5f)
    }
}
