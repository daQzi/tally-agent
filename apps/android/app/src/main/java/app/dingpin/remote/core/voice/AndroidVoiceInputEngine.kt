package app.dingpin.remote.core.voice

import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import androidx.core.content.ContextCompat
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.thread
import kotlin.math.abs
import kotlin.math.sqrt
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

enum class VoiceEngineCapability {
    IN_APP_STREAMING,
    INTENT_ONLY,
    KEYBOARD_IME_FALLBACK
}

data class VoiceInputUiState(
    val isListening: Boolean = false,
    val isTranscribing: Boolean = false,
    val partialText: String = "",
    val rmsLevel: Float = 0f,
    val errorMessage: String? = null,
    val suggestKeyboardMicFallback: Boolean = false,
    val needsSystemSettings: Boolean = false
)

/**
 * Multi-tier Android voice-to-text engine built to work reliably on both GMS and Chinese OEM ROMs
 * (ColorOS/Breeno, HyperOS/MIUI, OriginOS, HarmonyOS):
 *  1) Runtime RECORD_AUDIO check + System Settings deep-link if denied
 *  2) Host-assisted native recording via Android's own AudioRecord (16kHz PCM16 -> WAV sent to
 *     connected Mac's on-device SFSpeechRecognizer) — completely bypasses broken OEM speech apps!
 *  3) Local Android SpeechRecognizer fallback when not connected to a Mac host
 *  4) Clean keyboard-IME dictation guidance (never auto-launches broken OEM ACTION_RECOGNIZE_SPEECH
 *     popups that throw "似乎出错了呢 (2)" / "系统语音引擎需要您的授权").
 */
class AndroidVoiceInputEngine(private val context: Context) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private var recognizer: SpeechRecognizer? = null
    private var onFinalCallback: ((String) -> Unit)? = null
    private var onPartialCallback: ((String) -> Unit)? = null
    private var onFallbackToImeCallback: (() -> Unit)? = null
    private var onHostWavReadyCallback: ((ByteArray) -> Unit)? = null
    private var latestPartial: String = ""
    private var triedSecondaryRecognizer: Boolean = false
    private var activeLocale: Locale = Locale.getDefault()

    private val recordingHostAudio = AtomicBoolean(false)
    @Volatile private var activeAudioRecord: AudioRecord? = null
    @Volatile private var recordingThread: Thread? = null

    private val _state = MutableStateFlow(VoiceInputUiState())
    val state: StateFlow<VoiceInputUiState> = _state.asStateFlow()

    fun hasAudioPermission(): Boolean =
        ContextCompat.checkSelfPermission(context, android.Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED

    fun canLaunchSpeechIntent(locale: Locale = Locale.getDefault()): Boolean =
        runCatching { context.packageManager.resolveActivity(buildIntent(locale), 0) != null }
            .getOrDefault(false)

    fun detectCapability(): VoiceEngineCapability {
        val sysAvail = runCatching { SpeechRecognizer.isRecognitionAvailable(context) }.getOrDefault(false)
        if (sysAvail) return VoiceEngineCapability.IN_APP_STREAMING
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val onDevice = runCatching { SpeechRecognizer.isOnDeviceRecognitionAvailable(context) }.getOrDefault(false)
            if (onDevice) return VoiceEngineCapability.IN_APP_STREAMING
        }
        return VoiceEngineCapability.KEYBOARD_IME_FALLBACK
    }

    fun buildIntent(locale: Locale = Locale.getDefault(), prompt: String? = null): Intent =
        Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, locale.toLanguageTag())
            putExtra(RecognizerIntent.EXTRA_CALLING_PACKAGE, context.packageName)
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            if (!prompt.isNullOrBlank()) {
                putExtra(RecognizerIntent.EXTRA_PROMPT, prompt)
            }
        }

    /**
     * Records 16kHz mono PCM directly via AudioRecord (bypassing ColorOS/MIUI system voice apps)
     * and invokes [onAudioReady] with a standard WAV byte array when [finishListening] is called.
     */
    @SuppressLint("MissingPermission")
    fun startHostAssistedRecording(
        onAudioReady: (ByteArray) -> Unit,
        onError: ((String) -> Unit)? = null
    ): Boolean {
        if (!hasAudioPermission()) {
            _state.value = VoiceInputUiState(
                isListening = false,
                errorMessage = "未授予麦克风权限，请在系统设置中开启",
                needsSystemSettings = true
            )
            return false
        }
        stopAndDestroyInternal()
        onHostWavReadyCallback = onAudioReady

        val sampleRate = 16_000
        val minBuf = AudioRecord.getMinBufferSize(
            sampleRate,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT
        ).coerceAtLeast(3200)
        val recorder = runCatching {
            AudioRecord(
                MediaRecorder.AudioSource.VOICE_RECOGNITION,
                sampleRate,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                minBuf * 2
            )
        }.getOrNull() ?: runCatching {
            AudioRecord(
                MediaRecorder.AudioSource.MIC,
                sampleRate,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                minBuf * 2
            )
        }.getOrNull()

        if (recorder == null || recorder.state != AudioRecord.STATE_INITIALIZED) {
            runCatching { recorder?.release() }
            val msg = "麦克风初始化失败，请点击键盘麦克风语音输入"
            _state.value = VoiceInputUiState(
                isListening = false,
                errorMessage = msg,
                suggestKeyboardMicFallback = true
            )
            onError?.invoke(msg)
            return false
        }

        activeAudioRecord = recorder
        recordingHostAudio.set(true)
        _state.value = VoiceInputUiState(isListening = true, partialText = "正在录音… 松开转写，上滑取消")

        recordingThread = thread(name = "tally-voice-rec", isDaemon = true) {
            val pcmOut = ByteArrayOutputStream(sampleRate * 2 * 6)
            val shortBuf = ShortArray(1600)
            val maxBytes = sampleRate * 2 * 25 // 25s cap (~800KB WAV)
            val startMs = System.currentTimeMillis()
            try {
                recorder.startRecording()
                while (recordingHostAudio.get()) {
                    val read = recorder.read(shortBuf, 0, shortBuf.size)
                    if (read > 0) {
                        var sumSq = 0.0
                        val byteBuf = ByteBuffer.allocate(read * 2).order(ByteOrder.LITTLE_ENDIAN)
                        for (i in 0 until read) {
                            val s = shortBuf[i]
                            byteBuf.putShort(s)
                            sumSq += (s.toDouble() * s.toDouble())
                        }
                        pcmOut.write(byteBuf.array())
                        val rms = sqrt(sumSq / read) / 32768.0
                        val norm = (rms * 7.5).toFloat().coerceIn(0f, 1f)
                        if (_state.value.isListening) {
                            _state.value = _state.value.copy(rmsLevel = norm)
                        }
                        if (pcmOut.size() >= maxBytes || System.currentTimeMillis() - startMs >= 25_000L) {
                            recordingHostAudio.set(false)
                            break
                        }
                    } else if (read < 0) {
                        break
                    }
                }
            } catch (_: Throwable) {
                // handled below
            } finally {
                runCatching { recorder.stop() }
                runCatching { recorder.release() }
                if (activeAudioRecord === recorder) activeAudioRecord = null
            }

            val cb = onHostWavReadyCallback
            onHostWavReadyCallback = null
            val pcm = pcmOut.toByteArray()
            if (cb != null && pcm.size >= 9600) {
                val wav = wrapPcm16AsWav(pcm, sampleRate, 1)
                mainHandler.post {
                    _state.value = VoiceInputUiState(
                        isListening = false,
                        isTranscribing = true,
                        partialText = "正在由 Mac 端侧转写…"
                    )
                    cb.invoke(wav)
                }
            } else if (cb != null) {
                mainHandler.post {
                    _state.value = VoiceInputUiState(
                        isListening = false,
                        errorMessage = "说话时间太短，请按住按钮说话"
                    )
                }
            }
        }
        return true
    }

    fun markHostTranscriptionFinished(error: String? = null) {
        mainHandler.post {
            _state.value = VoiceInputUiState(
                isListening = false,
                isTranscribing = false,
                errorMessage = error,
                suggestKeyboardMicFallback = !error.isNullOrBlank()
            )
        }
    }

    fun startStreaming(
        locale: Locale = Locale.getDefault(),
        onPartial: (String) -> Unit,
        onFinal: (String) -> Unit,
        onFallbackToIntent: (() -> Unit)? = null
    ): Boolean {
        if (!hasAudioPermission()) {
            _state.value = VoiceInputUiState(
                isListening = false,
                errorMessage = "未授予麦克风权限，请在系统设置中开启",
                needsSystemSettings = true
            )
            return false
        }

        stopAndDestroyInternal()
        latestPartial = ""
        triedSecondaryRecognizer = false
        activeLocale = locale
        onPartialCallback = onPartial
        onFinalCallback = onFinal
        onFallbackToImeCallback = onFallbackToIntent

        val startRunnable = Runnable {
            startWithRecognizer(preferOnDevice = false)
        }

        if (Looper.myLooper() == Looper.getMainLooper()) {
            startRunnable.run()
        } else {
            mainHandler.post(startRunnable)
        }
        return true
    }

    private fun startWithRecognizer(preferOnDevice: Boolean) {
        val instance = createRecognizer(preferOnDevice)
            ?: if (!triedSecondaryRecognizer) {
                triedSecondaryRecognizer = true
                createRecognizer(!preferOnDevice)
            } else {
                null
            }

        if (instance == null) {
            triggerFallbackOrGuidance(null)
            return
        }

        recognizer = instance
        instance.setRecognitionListener(object : RecognitionListener {
            override fun onReadyForSpeech(params: Bundle?) {
                _state.value = VoiceInputUiState(isListening = true)
            }

            override fun onBeginningOfSpeech() = Unit

            override fun onRmsChanged(rmsdB: Float) {
                val norm = ((abs(rmsdB) + 2f) / 12f).coerceIn(0f, 1f)
                if (_state.value.isListening) {
                    _state.value = _state.value.copy(rmsLevel = norm)
                }
            }

            override fun onBufferReceived(buffer: ByteArray?) = Unit

            override fun onEndOfSpeech() = Unit

            override fun onError(error: Int) {
                val partialFallback = latestPartial.trim()
                if (partialFallback.isNotEmpty() &&
                    (error == SpeechRecognizer.ERROR_SPEECH_TIMEOUT || error == SpeechRecognizer.ERROR_NO_MATCH)
                ) {
                    onFinalCallback?.invoke(partialFallback)
                    _state.value = VoiceInputUiState(isListening = false)
                    stopAndDestroyInternal()
                    return
                }

                val serviceBlocked = error == SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS ||
                    error == SpeechRecognizer.ERROR_CLIENT ||
                    error == SpeechRecognizer.ERROR_RECOGNIZER_BUSY ||
                    error == SpeechRecognizer.ERROR_SERVER ||
                    error == SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED ||
                    error == SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE

                stopAndDestroyInternal()

                if (serviceBlocked && hasAudioPermission()) {
                    if (!triedSecondaryRecognizer) {
                        triedSecondaryRecognizer = true
                        val alt = createRecognizer(!preferOnDevice)
                        if (alt != null) {
                            runCatching { alt.destroy() }
                            startWithRecognizer(!preferOnDevice)
                            return
                        }
                    }
                    triggerFallbackOrGuidance(
                        "手机系统语音服务受限，已切换为输入法语音（点击键盘上的麦克风键即可说话）"
                    )
                    return
                }

                val missingAppPerm = error == SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS && !hasAudioPermission()
                _state.value = VoiceInputUiState(
                    isListening = false,
                    errorMessage = if (missingAppPerm) {
                        "未授予麦克风权限，请在系统设置中开启"
                    } else {
                        humanizeError(error)
                    },
                    suggestKeyboardMicFallback = !missingAppPerm && error != SpeechRecognizer.ERROR_NO_MATCH && error != SpeechRecognizer.ERROR_SPEECH_TIMEOUT,
                    needsSystemSettings = missingAppPerm
                )
            }

            override fun onResults(results: Bundle?) {
                val best = results
                    ?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                    ?.firstOrNull()
                    ?.trim()
                    .orEmpty()
                    .ifEmpty { latestPartial.trim() }
                if (best.isNotEmpty()) {
                    onFinalCallback?.invoke(best)
                }
                _state.value = VoiceInputUiState(isListening = false)
                stopAndDestroyInternal()
            }

            override fun onPartialResults(partialResults: Bundle?) {
                val text = partialResults
                    ?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                    ?.firstOrNull()
                    ?.trim()
                    .orEmpty()
                if (text.isNotEmpty()) {
                    latestPartial = text
                    _state.value = _state.value.copy(partialText = text)
                    onPartialCallback?.invoke(text)
                }
            }

            override fun onEvent(eventType: Int, params: Bundle?) = Unit
        })

        runCatching {
            _state.value = VoiceInputUiState(isListening = true)
            instance.startListening(buildIntent(activeLocale))
        }.onFailure { err ->
            stopAndDestroyInternal()
            triggerFallbackOrGuidance(err.localizedMessage)
        }
    }

    private fun triggerFallbackOrGuidance(message: String?) {
        val fallback = onFallbackToImeCallback
        if (fallback != null) {
            onFallbackToImeCallback = null
            _state.value = VoiceInputUiState(isListening = false)
            fallback.invoke()
        } else {
            _state.value = VoiceInputUiState(
                isListening = false,
                errorMessage = message ?: "手机系统语音服务受限，请直接点击输入法键盘上的麦克风键语音输入",
                suggestKeyboardMicFallback = true
            )
        }
    }

    fun finishListening() {
        if (recordingHostAudio.compareAndSet(true, false)) {
            return
        }
        mainHandler.post {
            val active = recognizer
            if (active != null && _state.value.isListening) {
                runCatching { active.stopListening() }
                val snapshotPartial = latestPartial.trim()
                mainHandler.postDelayed({
                    if (_state.value.isListening) {
                        if (snapshotPartial.isNotEmpty()) {
                            onFinalCallback?.invoke(snapshotPartial)
                        }
                        _state.value = VoiceInputUiState(isListening = false)
                        stopAndDestroyInternal()
                    }
                }, 650L)
            } else {
                _state.value = _state.value.copy(isListening = false)
            }
        }
    }

    fun cancel() {
        onHostWavReadyCallback = null
        recordingHostAudio.set(false)
        mainHandler.post {
            latestPartial = ""
            onFallbackToImeCallback = null
            _state.value = VoiceInputUiState(isListening = false, isTranscribing = false)
            stopAndDestroyInternal()
        }
    }

    fun showPermissionDenied(message: String) {
        _state.value = VoiceInputUiState(
            isListening = false,
            isTranscribing = false,
            errorMessage = message,
            suggestKeyboardMicFallback = true,
            needsSystemSettings = true
        )
    }

    fun showFallbackGuidance(message: String? = null) {
        _state.value = VoiceInputUiState(
            isListening = false,
            isTranscribing = false,
            errorMessage = message,
            suggestKeyboardMicFallback = true,
            needsSystemSettings = false
        )
    }

    fun clearError() {
        _state.value = _state.value.copy(
            errorMessage = null,
            suggestKeyboardMicFallback = false,
            needsSystemSettings = false
        )
    }

    fun release() {
        onHostWavReadyCallback = null
        recordingHostAudio.set(false)
        mainHandler.post { stopAndDestroyInternal() }
    }

    private fun createRecognizer(onDevice: Boolean): SpeechRecognizer? {
        if (onDevice) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                val avail = runCatching { SpeechRecognizer.isOnDeviceRecognitionAvailable(context) }.getOrDefault(false)
                if (avail) {
                    return runCatching { SpeechRecognizer.createOnDeviceSpeechRecognizer(context) }.getOrNull()
                }
            }
            return null
        }
        if (runCatching { SpeechRecognizer.isRecognitionAvailable(context) }.getOrDefault(false)) {
            return runCatching { SpeechRecognizer.createSpeechRecognizer(context) }.getOrNull()
        }
        return null
    }

    private fun stopAndDestroyInternal() {
        recordingHostAudio.set(false)
        recognizer?.let { r ->
            runCatching { r.cancel() }
            runCatching { r.destroy() }
        }
        recognizer = null
    }

    private fun humanizeError(code: Int): String = when (code) {
        SpeechRecognizer.ERROR_AUDIO -> "麦克风音频采集异常，请稍后重试"
        SpeechRecognizer.ERROR_NETWORK, SpeechRecognizer.ERROR_NETWORK_TIMEOUT -> "语音识别网络超时，请改用键盘语音键"
        SpeechRecognizer.ERROR_NO_MATCH, SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> "未检测到清晰语音，请再试一次"
        SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> "系统语音服务受限，请直接点击键盘上的麦克风键"
        else -> "当前设备系统语音服务不可用，请点击键盘麦克风直接语音输入"
    }

    companion object {
        fun openAppSettings(context: Context) {
            val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                data = Uri.fromParts("package", context.packageName, null)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            runCatching { context.startActivity(intent) }
        }

        fun openNotificationSettings(context: Context) {
            val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                    putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
            } else {
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                    data = Uri.fromParts("package", context.packageName, null)
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
            }
            runCatching { context.startActivity(intent) }
        }

        private fun wrapPcm16AsWav(pcm: ByteArray, sampleRate: Int, channels: Int): ByteArray {
            val byteRate = sampleRate * channels * 2
            val header = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
            header.put("RIFF".toByteArray(Charsets.US_ASCII))
            header.putInt(36 + pcm.size)
            header.put("WAVE".toByteArray(Charsets.US_ASCII))
            header.put("fmt ".toByteArray(Charsets.US_ASCII))
            header.putInt(16)
            header.putShort(1) // PCM
            header.putShort(channels.toShort())
            header.putInt(sampleRate)
            header.putInt(byteRate)
            header.putShort((channels * 2).toShort())
            header.putShort(16)
            header.put("data".toByteArray(Charsets.US_ASCII))
            header.putInt(pcm.size)
            return header.array() + pcm
        }
    }
}
