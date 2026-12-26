package app.dingpin.remote.ui.components

import android.Manifest
import android.app.Activity
import android.speech.RecognizerIntent
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.spring
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.ContentPaste
import androidx.compose.material.icons.rounded.Keyboard
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material.icons.rounded.VerticalAlignBottom
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.dingpin.remote.core.voice.AndroidVoiceInputEngine
import app.dingpin.remote.core.voice.VoiceEngineCapability
import app.dingpin.remote.ui.theme.LocalDingPinColors
import ren.onekb.openuu.L10n
import ren.onekb.openuu.MacKeyCodes
import ren.onekb.openuu.MacModifiers
import ren.onekb.openuu.tr

/**
 * Slim keyboard + built-in Voice Dictation strip docked right above the Android soft IME.
 */
@Composable
fun RemoteKeyboardStrip(
    visible: Boolean,
    stickyModifiers: Int,
    composingPreview: String,
    isSecureField: Boolean = false,
    showRefocusInput: Boolean = false,
    onRefocusInput: () -> Unit = {},
    onToggleStickyModifier: (Int) -> Unit,
    onKeyTap: (Int) -> Unit,
    onKeyCombo: (Int, Int) -> Unit = { _, _ -> },
    onQuickCommand: (String) -> Unit = {},
    onCommitText: (String) -> Unit = {},
    isHostVoiceAvailable: Boolean = false,
    onHostVoiceTranscribe: ((ByteArray, (Boolean, String, String) -> Unit) -> Unit)? = null,
    onPasteClipboard: () -> Unit,
    onDismissKeyboard: () -> Unit,
    modifier: Modifier = Modifier
) {
    val colors = LocalDingPinColors.current
    val context = LocalContext.current
    var showMoreShortcuts by rememberSaveable { mutableStateOf(false) }
    var showVoiceBar by rememberSaveable { mutableStateOf(false) }
    var voiceHoldMode by rememberSaveable { mutableStateOf(true) }
    var voiceCancelZone by remember { mutableStateOf(false) }
    var voiceDraft by rememberSaveable { mutableStateOf("") }
    val draftFocusRequester = remember { FocusRequester() }

    val voiceEngine = remember(context) { AndroidVoiceInputEngine(context) }
    val voiceState by voiceEngine.state.collectAsState()
    var voiceBaseDraft by remember { mutableStateOf("") }
    val keyboardController = LocalSoftwareKeyboardController.current

    DisposableEffect(voiceEngine) {
        onDispose { voiceEngine.release() }
    }

    fun focusVoiceBarForIme(message: String? = null) {
        showVoiceBar = true
        voiceHoldMode = false
        voiceEngine.showFallbackGuidance(message ?: "请直接点击键盘上的麦克风键语音输入")
        runCatching { draftFocusRequester.requestFocus() }
        keyboardController?.show()
    }

    fun startVoiceFlow() {
        showVoiceBar = true
        voiceEngine.clearError()
        voiceBaseDraft = voiceDraft
        if (isHostVoiceAvailable && onHostVoiceTranscribe != null) {
            voiceEngine.startHostAssistedRecording(
                onAudioReady = { wavBytes ->
                    onHostVoiceTranscribe(wavBytes) { ok, text, err ->
                        if (ok && text.isNotBlank()) {
                            val prefix = voiceBaseDraft.trim()
                            voiceDraft = if (prefix.isEmpty()) text else "$prefix $text"
                            voiceHoldMode = false
                            voiceEngine.markHostTranscriptionFinished(null)
                        } else {
                            val hint = when (err) {
                                "host_speech_permission_denied" -> "请在 Mac「系统设置 → 语音识别」授权 Tally，或点键盘麦克风输入"
                                else -> "端侧转写暂不可用，请点击键盘麦克风语音输入"
                            }
                            voiceEngine.markHostTranscriptionFinished(hint)
                        }
                    }
                },
                onError = { focusVoiceBarForIme(it) }
            )
            return
        }
        when (voiceEngine.detectCapability()) {
            VoiceEngineCapability.IN_APP_STREAMING -> {
                voiceEngine.startStreaming(
                    onPartial = { partial ->
                        val prefix = voiceBaseDraft.trim()
                        voiceDraft = if (prefix.isEmpty()) partial else "$prefix $partial"
                    },
                    onFinal = { finalText ->
                        val prefix = voiceBaseDraft.trim()
                        voiceDraft = if (prefix.isEmpty()) finalText else "$prefix $finalText"
                        voiceHoldMode = false
                    },
                    onFallbackToIntent = { focusVoiceBarForIme() }
                )
            }
            else -> focusVoiceBarForIme()
        }
    }

    val audioPermLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        if (granted) {
            showVoiceBar = true
            voiceHoldMode = true
            voiceEngine.clearError()
        } else {
            voiceEngine.showPermissionDenied(L10n.t("mobile.agent.voice_perm_denied"))
        }
    }

    AnimatedVisibility(
        visible = visible,
        enter = slideInVertically { it } + fadeIn(),
        exit = slideOutVertically { it } + fadeOut(),
        modifier = modifier
            .fillMaxWidth()
            .imePadding()
            .navigationBarsPadding()
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .background(colors.surface)
        ) {
            if (isSecureField) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .background(colors.recessed)
                        .padding(horizontal = 10.dp, vertical = 4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    Text(
                        text = "密码框安全输入 · 已自动关闭输入法联想与听写",
                        color = colors.muted,
                        fontSize = 11.sp,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            }
            if (!isSecureField && (voiceState.errorMessage != null || voiceState.suggestKeyboardMicFallback)) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .background(if (voiceState.needsSystemSettings) colors.vermilionSoft else colors.recessed)
                        .padding(horizontal = 10.dp, vertical = 5.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Text(
                        text = voiceState.errorMessage ?: tr("mobile.agent.voice_use_ime_fallback"),
                        color = if (voiceState.needsSystemSettings) colors.vermilion else colors.ink,
                        fontSize = 11.sp,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f)
                    )
                    if (voiceState.needsSystemSettings) {
                        Surface(
                            onClick = { AndroidVoiceInputEngine.openAppSettings(context) },
                            shape = RoundedCornerShape(999.dp),
                            color = colors.ctaStart
                        ) {
                            Text(
                                text = "去设置",
                                color = colors.ctaInk,
                                fontSize = 10.5.sp,
                                fontWeight = FontWeight.SemiBold,
                                modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp)
                            )
                        }
                    }
                }
            }

            if (showVoiceBar && !isSecureField) {
                WeChatVoiceRecordingHud(
                    isListening = voiceState.isListening,
                    isTranscribing = voiceState.isTranscribing,
                    isCancelZone = voiceCancelZone,
                    rmsLevel = voiceState.rmsLevel,
                    partialText = voiceState.partialText,
                    modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp)
                )
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 8.dp, vertical = 5.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    Surface(
                        onClick = {
                            if (voiceState.isListening) {
                                voiceEngine.cancel()
                            }
                            voiceHoldMode = !voiceHoldMode
                            if (!voiceHoldMode) {
                                runCatching { draftFocusRequester.requestFocus() }
                                keyboardController?.show()
                            } else {
                                keyboardController?.hide()
                            }
                        },
                        shape = RoundedCornerShape(8.dp),
                        color = colors.recessed
                    ) {
                        Box(
                            modifier = Modifier.size(34.dp),
                            contentAlignment = Alignment.Center
                        ) {
                            Icon(
                                imageVector = if (voiceHoldMode) Icons.Rounded.Keyboard else Icons.Rounded.Mic,
                                contentDescription = tr("mobile.remote.voice"),
                                tint = colors.ink,
                                modifier = Modifier.size(16.dp)
                            )
                        }
                    }

                    if (voiceHoldMode) {
                        WeChatHoldToTalkButton(
                            isListening = voiceState.isListening,
                            isTranscribing = voiceState.isTranscribing,
                            isCancelZone = voiceCancelZone,
                            hasPermission = voiceEngine.hasAudioPermission(),
                            height = 34.dp,
                            modifier = Modifier.weight(1f),
                            onCancelZoneChanged = { voiceCancelZone = it },
                            onRequestPermission = {
                                audioPermLauncher.launch(Manifest.permission.RECORD_AUDIO)
                            },
                            onStartRecording = { startVoiceFlow() },
                            onFinishRecording = { voiceEngine.finishListening() },
                            onCancelRecording = {
                                voiceEngine.cancel()
                                voiceDraft = voiceBaseDraft
                            }
                        )
                    } else {
                        Box(
                            modifier = Modifier
                                .weight(1f)
                                .height(34.dp)
                                .background(colors.recessed, RoundedCornerShape(8.dp))
                                .padding(horizontal = 10.dp),
                            contentAlignment = Alignment.CenterStart
                        ) {
                            if (voiceDraft.isEmpty()) {
                                Text(
                                    text = tr("ws.ime_placeholder"),
                                    color = colors.muted,
                                    fontSize = 12.sp,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                            BasicTextField(
                                value = voiceDraft,
                                onValueChange = { voiceDraft = it },
                                singleLine = true,
                                textStyle = TextStyle(color = colors.ink, fontSize = 12.5.sp),
                                cursorBrush = SolidColor(colors.azure),
                                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Send),
                                keyboardActions = KeyboardActions(onSend = {
                                    if (voiceState.isListening) voiceEngine.finishListening()
                                    if (voiceDraft.isNotEmpty()) {
                                        onCommitText(voiceDraft)
                                        voiceDraft = ""
                                    } else {
                                        onKeyTap(MacKeyCodes.RETURN)
                                    }
                                }),
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .focusRequester(draftFocusRequester)
                            )
                        }
                    }

                    val isEmptyDraft = voiceDraft.isEmpty()
                    val isCompactReturn = isEmptyDraft && voiceHoldMode
                    Surface(
                        onClick = {
                            if (voiceState.isListening) voiceEngine.finishListening()
                            if (voiceDraft.isNotEmpty()) {
                                onCommitText(voiceDraft)
                                voiceDraft = ""
                            } else {
                                onKeyTap(MacKeyCodes.RETURN)
                            }
                        },
                        shape = RoundedCornerShape(8.dp),
                        color = if (isCompactReturn) colors.recessed else colors.ctaStart,
                        border = if (isCompactReturn) BorderStroke(0.75.dp, colors.border) else null,
                        modifier = Modifier
                            .animateContentSize(animationSpec = spring(stiffness = 420f, dampingRatio = 0.78f))
                            .then(if (isEmptyDraft) Modifier.size(34.dp) else Modifier.height(34.dp))
                    ) {
                        Box(
                            modifier = Modifier.padding(horizontal = if (isEmptyDraft) 0.dp else 12.dp),
                            contentAlignment = Alignment.Center
                        ) {
                            Text(
                                text = if (isEmptyDraft) "↩" else tr("btn.send"),
                                color = if (isCompactReturn) colors.ink else colors.ctaInk,
                                fontSize = if (isEmptyDraft) 13.sp else 11.5.sp,
                                fontWeight = FontWeight.SemiBold
                            )
                        }
                    }
                }
            }

            if (composingPreview.isNotBlank()) {
                Text(
                    text = composingPreview,
                    color = colors.ink,
                    fontSize = 11.5.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier
                        .fillMaxWidth()
                        .background(colors.recessed)
                        .padding(horizontal = 12.dp, vertical = 4.dp)
                )
            }
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(36.dp)
                    .padding(horizontal = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp)
            ) {
                Row(
                    modifier = Modifier
                        .weight(1f)
                        .horizontalScroll(rememberScrollState()),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(5.dp)
                ) {
                    Surface(
                        onClick = {
                            if (!showVoiceBar) {
                                showVoiceBar = true
                                voiceHoldMode = true
                                keyboardController?.hide()
                                if (!voiceEngine.hasAudioPermission()) {
                                    audioPermLauncher.launch(Manifest.permission.RECORD_AUDIO)
                                }
                            } else if (voiceState.isListening) {
                                voiceEngine.finishListening()
                            } else {
                                showVoiceBar = false
                                voiceEngine.clearError()
                            }
                        },
                        shape = RoundedCornerShape(8.dp),
                        color = if (voiceState.isListening) colors.vermilion else if (showVoiceBar) colors.azureSoft else colors.recessed,
                        border = if (showVoiceBar || voiceState.isListening) null else BorderStroke(0.75.dp, colors.border)
                    ) {
                        Box(
                            modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp),
                            contentAlignment = Alignment.Center
                        ) {
                            Icon(
                                imageVector = if (voiceState.isListening) Icons.Rounded.Close else Icons.Rounded.Mic,
                                contentDescription = tr("mobile.remote.voice"),
                                tint = if (voiceState.isListening) Color.White else if (showVoiceBar) colors.azure else colors.ink,
                                modifier = Modifier.size(14.dp)
                            )
                        }
                    }

                    if (showRefocusInput) {
                        Surface(
                            onClick = onRefocusInput,
                            shape = RoundedCornerShape(8.dp),
                            color = colors.azureSoft,
                            border = BorderStroke(0.75.dp, colors.azure.copy(alpha = 0.35f))
                        ) {
                            Row(
                                modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(3.dp)
                            ) {
                                Icon(
                                    imageVector = Icons.Rounded.VerticalAlignBottom,
                                    contentDescription = tr("ws.ime_focus_input"),
                                    tint = colors.azure,
                                    modifier = Modifier.size(13.dp)
                                )
                                Text(
                                    text = tr("ws.ime_focus_input"),
                                    color = colors.azure,
                                    fontSize = 11.sp,
                                    fontWeight = FontWeight.SemiBold
                                )
                            }
                        }
                    }
                    StripKeyChip(
                        label = "⌘",
                        active = (stickyModifiers and MacModifiers.COMMAND) != 0,
                        onClick = { onToggleStickyModifier(MacModifiers.COMMAND) }
                    )
                    StripKeyChip(
                        label = "⌃",
                        active = (stickyModifiers and MacModifiers.CONTROL) != 0,
                        onClick = { onToggleStickyModifier(MacModifiers.CONTROL) }
                    )
                    StripKeyChip(
                        label = "⌥",
                        active = (stickyModifiers and MacModifiers.OPTION) != 0,
                        onClick = { onToggleStickyModifier(MacModifiers.OPTION) }
                    )
                    StripKeyChip(
                        label = "⇧",
                        active = (stickyModifiers and MacModifiers.SHIFT) != 0,
                        onClick = { onToggleStickyModifier(MacModifiers.SHIFT) }
                    )
                    StripKeyChip(label = "Esc", active = false, onClick = { onKeyTap(MacKeyCodes.ESCAPE) })
                    StripKeyChip(label = "Tab", active = false, onClick = { onKeyTap(MacKeyCodes.TAB) })
                    StripKeyChip(label = "y↩", active = false, onClick = { onQuickCommand("y") })
                    StripKeyChip(label = "n↩", active = false, onClick = { onQuickCommand("n") })
                    StripKeyChip(label = "⌃C", active = false, onClick = { onKeyCombo(MacKeyCodes.C, MacModifiers.CONTROL) })
                    StripKeyChip(label = "←", active = false, onClick = { onKeyTap(MacKeyCodes.LEFT) })
                    StripKeyChip(label = "↓", active = false, onClick = { onKeyTap(MacKeyCodes.DOWN) })
                    StripKeyChip(label = "↑", active = false, onClick = { onKeyTap(MacKeyCodes.UP) })
                    StripKeyChip(label = "→", active = false, onClick = { onKeyTap(MacKeyCodes.RIGHT) })
                    StripKeyChip(
                        label = tr("ws.kb_more_keys"),
                        active = showMoreShortcuts,
                        onClick = { showMoreShortcuts = !showMoreShortcuts }
                    )
                    Surface(
                        onClick = onPasteClipboard,
                        shape = RoundedCornerShape(8.dp),
                        color = colors.recessed,
                        border = BorderStroke(0.75.dp, colors.border)
                    ) {
                        Box(
                            modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp),
                            contentAlignment = Alignment.Center
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.ContentPaste,
                                contentDescription = tr("ws.paste"),
                                tint = colors.ink,
                                modifier = Modifier.size(14.dp)
                            )
                        }
                    }
                }
                Surface(
                    onClick = {
                        voiceEngine.cancel()
                        showVoiceBar = false
                        onDismissKeyboard()
                    },
                    shape = RoundedCornerShape(8.dp),
                    color = colors.recessed
                ) {
                    Text(
                        text = tr("remote.kb.dismiss"),
                        color = colors.ink,
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Bold,
                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp)
                    )
                }
            }
            if (showMoreShortcuts) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(34.dp)
                        .padding(horizontal = 8.dp)
                        .horizontalScroll(rememberScrollState()),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(5.dp)
                ) {
                    StripKeyChip(label = "⌘C", active = false, onClick = { onKeyCombo(MacKeyCodes.C, MacModifiers.COMMAND) })
                    StripKeyChip(label = "⌘V", active = false, onClick = { onKeyCombo(MacKeyCodes.V, MacModifiers.COMMAND) })
                    StripKeyChip(label = "⌘X", active = false, onClick = { onKeyCombo(MacKeyCodes.X, MacModifiers.COMMAND) })
                    StripKeyChip(label = "⌘Z", active = false, onClick = { onKeyCombo(MacKeyCodes.Z, MacModifiers.COMMAND) })
                    StripKeyChip(label = "⌘A", active = false, onClick = { onKeyCombo(MacKeyCodes.A, MacModifiers.COMMAND) })
                    StripKeyChip(label = "⌘S", active = false, onClick = { onKeyCombo(MacKeyCodes.S, MacModifiers.COMMAND) })
                    StripKeyChip(label = "⌘Space", active = false, onClick = { onKeyCombo(MacKeyCodes.SPACE, MacModifiers.COMMAND) })
                    StripKeyChip(label = "⌘Tab", active = false, onClick = { onKeyCombo(MacKeyCodes.TAB, MacModifiers.COMMAND) })
                    StripKeyChip(label = "Home", active = false, onClick = { onKeyTap(MacKeyCodes.HOME) })
                    StripKeyChip(label = "End", active = false, onClick = { onKeyTap(MacKeyCodes.END) })
                    StripKeyChip(label = "PgUp", active = false, onClick = { onKeyTap(MacKeyCodes.PAGE_UP) })
                    StripKeyChip(label = "PgDn", active = false, onClick = { onKeyTap(MacKeyCodes.PAGE_DOWN) })
                }
            }
        }
    }
}

@Composable
private fun StripKeyChip(
    label: String,
    active: Boolean,
    onClick: () -> Unit
) {
    val colors = LocalDingPinColors.current
    Surface(
        onClick = onClick,
        shape = RoundedCornerShape(8.dp),
        color = if (active) colors.azureSoft else colors.recessed,
        border = if (active) null else BorderStroke(0.75.dp, colors.border)
    ) {
        Text(
            text = label,
            color = if (active) colors.azure else colors.ink,
            fontSize = 11.5.sp,
            fontWeight = FontWeight.SemiBold,
            modifier = Modifier.padding(horizontal = 9.dp, vertical = 4.dp)
        )
    }
}
