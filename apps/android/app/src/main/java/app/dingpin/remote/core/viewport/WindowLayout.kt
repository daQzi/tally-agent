package app.dingpin.remote.core.viewport

import kotlinx.serialization.Serializable

@Serializable
data class LayoutCapabilities(
    val protocolVersion: Int,
    val supportsDedicatedDisplay: Boolean,
    val supportsMaximize: Boolean
)

enum class LayoutChoice { ORIGINAL, MAXIMIZE, DEDICATED, RESTORE }

@Serializable
data class LayoutReport(
    val protocolVersion: Int, val targetEpoch: Long, val clientRevision: Long, val stateRevision: Long,
    val windowId: Long, val layoutSessionId: String, val requestId: String, val bundleId: String,
    val phase: String, val result: String, val effectiveMode: String, val reason: String,
    val maximizeActive: Boolean, val restorePending: Boolean,
    val allowControl: Boolean, val adjustable: Boolean, val blockedReason: String
) {
    fun isNewer(previous: LayoutReport) = layoutSessionId == previous.layoutSessionId &&
        targetEpoch == previous.targetEpoch && windowId == previous.windowId &&
        bundleId == previous.bundleId && stateRevision > previous.stateRevision

    val success get() = result == "applied" || result == "applied_limited"
    fun matches(choice: LayoutChoice) = success && !restorePending &&
        effectiveMode == (if (choice == LayoutChoice.DEDICATED) "dedicated" else "original") &&
        maximizeActive == (choice == LayoutChoice.MAXIMIZE)

    val message get() = when {
        restorePending -> "layout.restore"
        reason == "protocol_mismatch" -> "layout.update"
        phase == "user_overridden" -> "layout.overridden"
        blockedReason == "accessibility_required" -> "ws.adapt_perm"
        blockedReason == "fullscreen_window" || reason == "fullscreen_window" -> "ws.adapt_fullscreen"
        !allowControl -> "ws.adapt_readonly"
        !adjustable -> "layout.failed"
        !success -> "layout.failed"
        result == "applied_limited" -> "layout.limited"
        else -> ""
    }
}
