package ren.onekb.openuu

import android.content.Context

interface NativeCallbackListener {
    fun onControl(json: String)
    fun onVideo(
        codec: Int,
        flags: Int,
        windowId: Int,
        timestampUs: Long,
        width: Int,
        height: Int,
        data: ByteArray
    )
    fun onAudio(
        codec: Int,
        flags: Int,
        channels: Int,
        sampleRate: Int,
        timestampUs: Long,
        data: ByteArray
    )
    fun onStatus(msg: String)
    fun onProbeResult(json: String)
    fun onDiagProgress(step: String) {}
    fun onDiagResult(json: String) {}
}

/**
 * Pure OpenUU Android Client JNI bridge (Android Host / ADB / Accessibility methods omitted).
 */
object OpenUUNativeBridge {
    init {
        System.loadLibrary("openuu_jni")
    }

    @JvmStatic
    external fun nativeInitAndroidContext(context: Context): Int

    @JvmStatic
    external fun nativeSetAppDirs(configDir: String?, cacheDir: String?): Int

    @JvmStatic
    external fun nativeCreateRuntime(deviceName: String, listener: NativeCallbackListener): Long

    @JvmStatic
    external fun nativeDestroyRuntime(handle: Long)

    @JvmStatic
    external fun nativeStartDiscovery(handle: Long): Int

    @JvmStatic
    external fun nativeStopDiscovery(handle: Long)

    @JvmStatic
    external fun nativeGetTailscaleAddresses(): String

    @JvmStatic
    external fun nativeConnectInMode(handle: Long, target: String, port: Int, pin: String, options: String): Int

    @JvmStatic
    external fun nativeDiagnoseTargetInMode(handle: Long, target: String, port: Int, pin: String, options: String): Int

    @JvmStatic
    external fun nativeListPeersJson(handle: Long): String

    @JvmStatic
    external fun nativeConnectSmart(
        handle: Long,
        target: String,
        defaultPort: Int,
        pin: String
    ): Int

    @JvmStatic
    external fun nativeConnectClient(
        handle: Long,
        hostIp: String,
        port: Int,
        pin: String
    ): Int

    @JvmStatic
    external fun nativeDisconnect(handle: Long)

    @JvmStatic
    external fun nativeNotifyNetworkChange(handle: Long)

    @JvmStatic
    external fun nativeGetIdentityJson(handle: Long): String

    @JvmStatic
    external fun nativeSetWanConfigJson(handle: Long, wanJson: String): Int
    @JvmStatic
    external fun nativeGetManagedWanConfigJson(): String
    @JvmStatic
    external fun nativeGetCloudConfigJson(): String
    @JvmStatic
    external fun nativeCloudHttpRequestJson(requestJson: String): String
    @JvmStatic
    external fun nativeVerifyEd25519B64(pubkeyB64: String, payloadB64: String, signatureB64: String): Int
    @JvmStatic
    external fun nativeSetRuntimeRelayAuthJson(handle: Long, relayJson: String): Int

    fun getCloudConfigJsonSafe(): String = runCatching { nativeGetCloudConfigJson() }.getOrDefault("{}")

    fun cloudHttpRequestJsonSafe(requestJson: String): String =
        runCatching { nativeCloudHttpRequestJson(requestJson) }
            .getOrDefault("{\"status\":0,\"body\":\"\",\"error\":\"native bridge unavailable\"}")

    fun verifyEd25519B64Safe(pubkeyB64: String, payloadB64: String, signatureB64: String): Boolean =
        runCatching { nativeVerifyEd25519B64(pubkeyB64, payloadB64, signatureB64) == 1 }.getOrDefault(false)

    fun setRuntimeRelayAuthJsonSafe(handle: Long, relayJson: String): Boolean =
        if (handle == 0L) false else runCatching { nativeSetRuntimeRelayAuthJson(handle, relayJson) == 0 }.getOrDefault(false)
    external fun nativeGetNetworkOverrideJson(directory: String): String
    external fun nativeSetNetworkOverrideJson(directory: String, settings: String): Int
    external fun nativeCheckNetworkEndpoints(settings: String): Int
    @JvmStatic
    external fun nativeFetchSelfHostedBootstrapJson(coordUrl: String): String
    @JvmStatic
    external fun nativeCheckAppUpdateJson(request: String): String

    @JvmStatic
    external fun nativeRemoveTrustedPeer(handle: Long, deviceId: String): Int

    @JvmStatic
    external fun nativeProbeDevicesOnline(handle: Long, queriesJson: String): Int

    @JvmStatic
    external fun nativeRequestAppList(handle: Long): Int

    @JvmStatic
    external fun nativeRequestAppListEx(handle: Long, includeInstalled: Boolean): Int

    @JvmStatic
    external fun nativeSendAppAction(handle: Long, action: Int, bundleId: String, pid: Int, windowId: Int): Int

    @JvmStatic
    external fun nativeStartRemoteSession(handle: Long, bundleId: String, windowId: Int): Int

    @JvmStatic
    external fun nativeStopRemoteSession(handle: Long, windowId: Int): Int

    @JvmStatic
    external fun nativeSendMouseEvent(
        handle: Long,
        windowId: Int,
        x: Float,
        y: Float,
        eventType: Int,
        button: Int,
        clickCount: Int,
        modifiers: Int
    ): Int

    @JvmStatic
    external fun nativeSendScrollEvent(
        handle: Long,
        windowId: Int,
        x: Float,
        y: Float,
        deltaX: Float,
        deltaY: Float,
        isContinuous: Boolean,
        modifiers: Int
    ): Int

    @JvmStatic
    external fun nativeSendKeyEvent(
        handle: Long,
        windowId: Int,
        keyCode: Int,
        isDown: Boolean,
        isRepeat: Boolean,
        modifiers: Int
    ): Int

    @JvmStatic
    external fun nativeSendTextCommit(handle: Long, windowId: Int, utf8Text: String): Int

    @JvmStatic
    external fun nativeRequestKeyframe(handle: Long, windowId: Int): Int

    @JvmStatic
    external fun nativeSendAudioControl(handle: Long, enabled: Boolean, muteHost: Boolean): Int

    @JvmStatic
    external fun nativeSendStreamQuality(
        handle: Long,
        qualityMode: Int,
        maxLongEdge: Int,
        maxFps: Int,
        maxBitrateKbps: Int,
        preferHevc: Boolean,
        hevcUnsupported: Boolean = false
    ): Int

    @JvmStatic
    external fun nativeSendResizeWindow(
        handle: Long,
        windowId: Int,
        width: Float,
        height: Float
    ): Int

    @JvmStatic
    external fun nativeSendClipboardText(
        handle: Long,
        contentHash: String,
        utf8Text: String
    ): Int

    @JvmStatic
    external fun nativeSendClipboardImage(
        handle: Long,
        contentHash: String,
        mimeType: String,
        imageData: ByteArray
    ): Int

    @JvmStatic
    external fun nativeSendFileBlob(
        handle: Long,
        windowId: Int,
        x: Float,
        y: Float,
        blobId: String,
        filename: String,
        localPath: String
    ): Int

    @JvmStatic
    external fun nativeGenerateAccessCode(strongAlphanumeric: Boolean): String

    @JvmStatic
    external fun nativeSendDingPinExt(
        handle: Long,
        kind: String,
        payloadJson: String
    ): Int

    @JvmStatic
    external fun nativeSendScrollEventPhased(
        handle: Long,
        windowId: Int,
        x: Float,
        y: Float,
        deltaX: Float,
        deltaY: Float,
        isContinuous: Boolean,
        modifiers: Int,
        scrollPhase: Int,
        momentumPhase: Int
    ): Int

    @JvmStatic
    external fun nativeSendMobileViewport(
        handle: Long,
        enabled: Boolean,
        canvasWidthPt: Float,
        canvasHeightPt: Float,
        devicePixelRatio: Float,
        preferredBaseWidth: Int,
        deviceKind: String,
        targetWindowId: Int,
        fontZoomDelta: Int,
        hasDefaultZoomOverride: Boolean,
        defaultZoomSteps: Int,
        heightOverflowPolicy: Int,
        deferRestoreUntilDisconnect: Boolean,
        hasDisconnectGraceOverride: Boolean,
        disconnectGraceSecs: Int,
        forceRestoreAll: Boolean
    ): Int

    @JvmStatic
    external fun nativeUpdateHostDiagState(
        handle: Long,
        activeStreams: Int,
        targetFps: Int,
        dynamicResEnabled: Boolean,
        hasScreenPermission: Boolean,
        hasInputPermission: Boolean
    ): Int

    @JvmStatic
    external fun nativeDiagnoseActiveSession(handle: Long): Int

    @JvmStatic
    external fun nativeDiagnoseTarget(
        handle: Long,
        target: String,
        defaultPort: Int,
        pin: String
    ): Int

    @JvmStatic
    external fun nativeCancelDiagnosis(handle: Long)
}
