package ren.onekb.openuu

/** Owned by the decoder thread. A missing reference invalidates the rest of that GOP. */
internal class DecoderInputGate {
    var waitingForKeyframe = true
        private set

    fun reset() {
        waitingForKeyframe = true
    }

    fun submit(isIdr: Boolean, enqueue: () -> Boolean, drain: () -> Unit): Boolean {
        if (waitingForKeyframe && !isIdr) return false
        waitingForKeyframe = true
        if (!enqueue()) {
            drain()
            if (!enqueue()) return false
        }
        waitingForKeyframe = false
        return true
    }
}
