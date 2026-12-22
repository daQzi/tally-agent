package ren.onekb.openuu

internal enum class TwoFingerIntent { PENDING, SCROLL, TRANSFORM }

// Only consult while undecided: a scroll must not become a pinch mid-gesture.
internal fun twoFingerIntent(
    trackpad: Boolean,
    zoomed: Boolean,
    spanChange: Float,
    centerTravel: Float,
    slop: Float,
    canScroll: Boolean = true,
    zoomLocked: Boolean = false
): TwoFingerIntent = when {
    !zoomLocked && spanChange > slop && spanChange > centerTravel -> TwoFingerIntent.TRANSFORM
    centerTravel > slop && (!canScroll || (!trackpad && zoomed && !zoomLocked)) -> TwoFingerIntent.TRANSFORM
    centerTravel > slop -> TwoFingerIntent.SCROLL
    else -> TwoFingerIntent.PENDING
}
