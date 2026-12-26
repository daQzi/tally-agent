package app.dingpin.remote.ui.screens

import android.Manifest
import android.app.Activity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.spring
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Send
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Keyboard
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Warning
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.dingpin.remote.core.voice.AndroidVoiceInputEngine
import app.dingpin.remote.core.voice.VoiceEngineCapability
import app.dingpin.remote.ui.components.WeChatHoldToTalkButton
import app.dingpin.remote.ui.components.WeChatVoiceRecordingHud
import app.dingpin.remote.ui.theme.LocalDingPinColors
import java.util.Locale
import ren.onekb.openuu.L10n
import ren.onekb.openuu.OpenUUViewModel
import ren.onekb.openuu.tr

@Composable
fun RemoteTerminalSheetContent(
    viewModel: OpenUUViewModel,
    initialCwd: String? = null,
    onClose: () -> Unit
) {
    val colors = LocalDingPinColors.current
    val context = LocalContext.current
    val connected by viewModel.remoteTermConnected.collectAsState()
    val connecting by viewModel.remoteTermConnecting.collectAsState()
    val cwd by viewModel.remoteTermCwd.collectAsState()
    val output by viewModel.remoteTermOutput.collectAsState()
    val error by viewModel.remoteTermError.collectAsState()

    var commandText by remember { mutableStateOf("") }
    var voiceBaseText by remember { mutableStateOf("") }
    var voiceHoldMode by remember { mutableStateOf(false) }
    var voiceCancelZone by remember { mutableStateOf(false) }
    val scrollState = rememberScrollState()
    val voiceEngine = remember(context) { AndroidVoiceInputEngine(context) }
    val voiceState by voiceEngine.state.collectAsState()
    val inputFocusRequester = remember { FocusRequester() }
    val keyboardController = LocalSoftwareKeyboardController.current

    fun focusTerminalForImeVoice(message: String? = null) {
        voiceEngine.showFallbackGuidance(message ?: "请直接点击键盘上的麦克风键语音输入")
        runCatching { inputFocusRequester.requestFocus() }
        keyboardController?.show()
    }

    fun startVoiceFlow() {
        voiceEngine.clearError()
        voiceBaseText = commandText
        if (viewModel.isConnectedToHostForVoice) {
            voiceEngine.startHostAssistedRecording(
                onAudioReady = { wavBytes ->
                    viewModel.requestHostVoiceTranscription(wavBytes) { ok, text, err ->
                        if (ok && text.isNotBlank()) {
                            val base = voiceBaseText.trim()
                            commandText = if (base.isEmpty()) text else "$base $text"
                            voiceHoldMode = false
                            voiceEngine.markHostTranscriptionFinished(null)
                        } else {
                            val hint = when (err) {
                                "host_speech_permission_denied" -> "请在 Mac「系统设置 → 语音识别」授权 Tally，或点击键盘麦克风"
                                else -> "端侧转写暂不可用，请点击键盘麦克风语音输入"
                            }
                            voiceEngine.markHostTranscriptionFinished(hint)
                        }
                    }
                },
                onError = { focusTerminalForImeVoice(it) }
            )
        } else {
            when (voiceEngine.detectCapability()) {
                VoiceEngineCapability.IN_APP_STREAMING -> {
                    voiceEngine.startStreaming(
                        locale = Locale.getDefault(),
                        onPartial = { partial ->
                            val base = voiceBaseText.trim()
                            if (partial.isNotBlank()) {
                                commandText = if (base.isEmpty()) partial else "$base $partial"
                            }
                        },
                        onFinal = { finalText ->
                            val base = voiceBaseText.trim()
                            if (finalText.isNotBlank()) {
                                commandText = if (base.isEmpty()) finalText else "$base $finalText"
                                voiceHoldMode = false
                            }
                        },
                        onFallbackToIntent = { focusTerminalForImeVoice() }
                    )
                }
                else -> focusTerminalForImeVoice()
            }
        }
    }

    val micPermLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestPermission()
    ) { granted ->
        if (granted) {
            voiceHoldMode = true
            voiceEngine.clearError()
        } else {
            voiceEngine.showPermissionDenied(L10n.t("mobile.agent.voice_perm_denied"))
        }
    }

    LaunchedEffect(initialCwd) {
        if (!connected && !connecting) {
            viewModel.openRemoteTerminal(cwd = initialCwd)
        }
    }

    LaunchedEffect(output.length) {
        scrollState.scrollTo(scrollState.maxValue)
    }

    DisposableEffect(Unit) {
        onDispose {
            voiceEngine.release()
        }
    }

    fun sendLine() {
        if (!connected) return
        if (voiceState.isListening) voiceEngine.finishListening()
        val line = commandText
        commandText = ""
        viewModel.sendRemoteTerminalInput(line + "\n")
    }

    val quickKeys = remember {
        listOf(
            "Ctrl+C" to byteArrayOf(0x03),
            "Tab" to byteArrayOf(0x09),
            "Esc" to byteArrayOf(0x1B),
            "↑" to byteArrayOf(0x1B, 0x5B, 0x41),
            "↓" to byteArrayOf(0x1B, 0x5B, 0x42),
            "|" to "|".toByteArray(),
            "/" to "/".toByteArray(),
            "~" to "~".toByteArray(),
            "Ctrl+D" to byteArrayOf(0x04)
        )
    }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .fillMaxHeight(0.90f)
            .background(colors.canvas)
            .navigationBarsPadding()
            .imePadding()
    ) {
        // Header
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .background(colors.surface)
                .padding(horizontal = 12.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Box(
                modifier = Modifier
                    .size(8.dp)
                    .clip(CircleShape)
                    .background(
                        when {
                            connected -> colors.emerald
                            connecting -> colors.azure
                            else -> colors.vermilion
                        }
                    )
            )
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = tr("mobile.remote.terminal"),
                    color = colors.ink,
                    fontSize = 15.sp,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1
                )
                Text(
                    text = cwd.ifBlank {
                        when {
                            connected -> L10n.t("mobile.term.connected")
                            connecting -> L10n.t("mobile.term.connecting")
                            else -> L10n.t("mobile.term.closed")
                        }
                    },
                    color = colors.muted,
                    fontSize = 11.sp,
                    fontFamily = FontFamily.Monospace,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
            Surface(
                onClick = { viewModel.clearRemoteTerminalOutput() },
                shape = RoundedCornerShape(7.dp),
                color = colors.canvas
            ) {
                Text(
                    text = tr("mobile.term.clear"),
                    color = colors.ink,
                    fontSize = 11.5.sp,
                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp)
                )
            }
            IconButton(
                onClick = { viewModel.openRemoteTerminal(cwd = initialCwd) },
                modifier = Modifier.size(34.dp)
            ) {
                Icon(Icons.Rounded.Refresh, contentDescription = tr("mobile.term.reconnect"), tint = colors.ink, modifier = Modifier.size(18.dp))
            }
            IconButton(
                onClick = {
                    voiceEngine.release()
                    viewModel.closeRemoteTerminal()
                    onClose()
                },
                modifier = Modifier.size(34.dp)
            ) {
                Icon(Icons.Rounded.Close, contentDescription = tr("btn.close"), tint = colors.ink, modifier = Modifier.size(18.dp))
            }
        }
        HorizontalDivider(thickness = 0.5.dp, color = colors.border)

        if (!error.isNullOrBlank()) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(colors.vermilionSoft)
                    .padding(horizontal = 14.dp, vertical = 9.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Icon(Icons.Rounded.Warning, contentDescription = null, tint = colors.vermilion, modifier = Modifier.size(15.dp))
                Text(error.orEmpty(), color = colors.vermilion, fontSize = 12.sp, modifier = Modifier.weight(1f))
                Text(
                    text = tr("mobile.term.reconnect"),
                    color = colors.azure,
                    fontSize = 12.sp,
                    fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.clickable { viewModel.openRemoteTerminal(cwd = initialCwd) }
                )
            }
        }

        // Terminal output viewport
        Box(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
                .background(Color(0xFF0E1014))
                .verticalScroll(scrollState)
                .padding(12.dp)
        ) {
            SelectionContainer {
                Text(
                    text = output.ifEmpty {
                        if (connecting) L10n.t("mobile.term.connecting") else "$ "
                    },
                    color = Color(0xFFE6EBF0),
                    fontSize = 12.5.sp,
                    lineHeight = 17.sp,
                    fontFamily = FontFamily.Monospace
                )
            }
        }

        // WeChat-style floating recording HUD + permission / IME guidance banner
        WeChatVoiceRecordingHud(
            isListening = voiceState.isListening,
            isTranscribing = voiceState.isTranscribing,
            isCancelZone = voiceCancelZone,
            rmsLevel = voiceState.rmsLevel,
            partialText = voiceState.partialText,
            modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp)
        )
        if (!voiceState.isListening && !voiceState.isTranscribing &&
            (!voiceState.errorMessage.isNullOrBlank() || voiceState.suggestKeyboardMicFallback)
        ) {
            HorizontalDivider(thickness = 0.5.dp, color = colors.border)
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(if (voiceState.needsSystemSettings) colors.vermilionSoft else colors.recessed)
                    .padding(horizontal = 12.dp, vertical = 7.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Icon(
                    Icons.Rounded.Warning,
                    contentDescription = null,
                    tint = if (voiceState.needsSystemSettings) colors.vermilion else colors.amber,
                    modifier = Modifier.size(15.dp)
                )
                Text(
                    text = voiceState.errorMessage ?: tr("mobile.agent.voice_use_ime_fallback"),
                    color = colors.ink,
                    fontSize = 11.5.sp,
                    lineHeight = 15.sp,
                    modifier = Modifier.weight(1f)
                )
                if (voiceState.needsSystemSettings) {
                    Surface(
                        onClick = { AndroidVoiceInputEngine.openAppSettings(context) },
                        shape = CircleShape,
                        color = colors.ctaStart
                    ) {
                        Text(
                            text = "去设置",
                            color = colors.ctaInk,
                            fontSize = 11.sp,
                            fontWeight = FontWeight.SemiBold,
                            modifier = Modifier.padding(horizontal = 9.dp, vertical = 4.dp)
                        )
                    }
                } else {
                    Surface(
                        onClick = {
                            runCatching { inputFocusRequester.requestFocus() }
                            keyboardController?.show()
                        },
                        shape = CircleShape,
                        color = colors.surface,
                        border = BorderStroke(0.6.dp, colors.border)
                    ) {
                        Text(
                            text = "键盘语音",
                            color = colors.ink,
                            fontSize = 11.sp,
                            fontWeight = FontWeight.Medium,
                            modifier = Modifier.padding(horizontal = 9.dp, vertical = 4.dp)
                        )
                    }
                }
                IconButton(
                    onClick = { voiceEngine.clearError() },
                    modifier = Modifier.size(24.dp)
                ) {
                    Icon(Icons.Rounded.Close, contentDescription = tr("btn.close"), tint = colors.muted, modifier = Modifier.size(14.dp))
                }
            }
        }

        // Quick accessory keys
        HorizontalDivider(thickness = 0.5.dp, color = colors.border)
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .background(colors.surface)
                .horizontalScroll(rememberScrollState())
                .padding(horizontal = 10.dp, vertical = 6.dp),
            horizontalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            quickKeys.forEach { (label, bytes) ->
                Surface(
                    onClick = { viewModel.sendRemoteTerminalRawBytes(bytes) },
                    shape = RoundedCornerShape(6.dp),
                    color = colors.canvas
                ) {
                    Text(
                        text = label,
                        color = if (label == "Ctrl+C") colors.vermilion else colors.ink,
                        fontSize = 11.5.sp,
                        fontFamily = FontFamily.Monospace,
                        fontWeight = FontWeight.Medium,
                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp)
                    )
                }
            }
        }

        // Input bar (WeChat-style toggle between Keyboard Input & Hold-to-Talk Bar)
        HorizontalDivider(thickness = 0.5.dp, color = colors.border)
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .background(colors.surface)
                .padding(horizontal = 10.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Surface(
                onClick = {
                    if (voiceState.isListening) {
                        voiceEngine.cancel()
                    }
                    if (!voiceHoldMode && !voiceEngine.hasAudioPermission()) {
                        micPermLauncher.launch(Manifest.permission.RECORD_AUDIO)
                    } else {
                        voiceHoldMode = !voiceHoldMode
                        if (voiceHoldMode) {
                            keyboardController?.hide()
                        } else {
                            runCatching { inputFocusRequester.requestFocus() }
                            keyboardController?.show()
                        }
                    }
                },
                shape = CircleShape,
                color = if (voiceHoldMode) colors.azureSoft else colors.canvas,
                modifier = Modifier.size(38.dp)
            ) {
                Box(contentAlignment = Alignment.Center) {
                    Icon(
                        if (voiceHoldMode) Icons.Rounded.Keyboard else Icons.Rounded.Mic,
                        contentDescription = tr("mobile.agent.voice_btn"),
                        tint = if (voiceHoldMode) colors.azure else colors.ink,
                        modifier = Modifier.size(18.dp)
                    )
                }
            }

            if (voiceHoldMode) {
                WeChatHoldToTalkButton(
                    isListening = voiceState.isListening,
                    isTranscribing = voiceState.isTranscribing,
                    isCancelZone = voiceCancelZone,
                    hasPermission = voiceEngine.hasAudioPermission(),
                    height = 38.dp,
                    modifier = Modifier.weight(1f),
                    onCancelZoneChanged = { voiceCancelZone = it },
                    onRequestPermission = {
                        micPermLauncher.launch(Manifest.permission.RECORD_AUDIO)
                    },
                    onStartRecording = { startVoiceFlow() },
                    onFinishRecording = { voiceEngine.finishListening() },
                    onCancelRecording = {
                        voiceEngine.cancel()
                        commandText = voiceBaseText
                    }
                )
            } else {
                Box(
                    modifier = Modifier
                        .weight(1f)
                        .height(38.dp)
                        .clip(RoundedCornerShape(9.dp))
                        .background(colors.canvas)
                        .padding(horizontal = 12.dp),
                    contentAlignment = Alignment.CenterStart
                ) {
                    if (commandText.isEmpty()) {
                        Text(
                            text = tr("mobile.term.input_placeholder"),
                            color = colors.muted,
                            fontSize = 13.5.sp,
                            fontFamily = FontFamily.Monospace
                        )
                    }
                    BasicTextField(
                        value = commandText,
                        onValueChange = { commandText = it },
                        singleLine = true,
                        textStyle = TextStyle(
                            color = colors.ink,
                            fontSize = 13.5.sp,
                            fontFamily = FontFamily.Monospace
                        ),
                        cursorBrush = SolidColor(colors.azure),
                        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Send),
                        keyboardActions = KeyboardActions(onSend = { sendLine() }),
                        modifier = Modifier
                            .fillMaxWidth()
                            .focusRequester(inputFocusRequester)
                    )
                }
            }

            val compactSend = voiceHoldMode && commandText.isBlank()
            Surface(
                onClick = { sendLine() },
                enabled = connected,
                shape = RoundedCornerShape(9.dp),
                color = when {
                    !connected -> colors.muted.copy(alpha = 0.28f)
                    compactSend -> colors.canvas
                    else -> colors.azure
                },
                border = if (compactSend) BorderStroke(0.75.dp, colors.border) else null,
                modifier = Modifier
                    .animateContentSize(animationSpec = spring(stiffness = 420f, dampingRatio = 0.78f))
                    .then(if (compactSend) Modifier.size(38.dp) else Modifier.height(38.dp))
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = if (compactSend) 0.dp else 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.Center
                ) {
                    Icon(
                        Icons.AutoMirrored.Rounded.Send,
                        contentDescription = tr("mobile.term.send"),
                        tint = if (compactSend) (if (connected) colors.ink else colors.muted) else Color.White,
                        modifier = Modifier.size(if (compactSend) 16.dp else 15.dp)
                    )
                    if (!compactSend) {
                        Spacer(Modifier.width(4.dp))
                        Text(tr("mobile.term.send"), color = Color.White, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                    }
                }
            }
        }
    }
}
