package app.dingpin.remote.ui.components

import androidx.compose.animation.AnimatedVisibility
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
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.ContentPaste
import androidx.compose.material.icons.rounded.VerticalAlignBottom
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.dingpin.remote.ui.theme.LocalDingPinColors
import ren.onekb.openuu.MacKeyCodes
import ren.onekb.openuu.MacModifiers
import ren.onekb.openuu.tr

/**
 * Single slim 36dp quick-key & modifier strip docked right above the Android soft IME.
 */
@Composable
fun RemoteKeyboardStrip(
    visible: Boolean,
    stickyModifiers: Int,
    composingPreview: String,
    showRefocusInput: Boolean = false,
    onRefocusInput: () -> Unit = {},
    onToggleStickyModifier: (Int) -> Unit,
    onKeyTap: (Int) -> Unit,
    onKeyCombo: (Int, Int) -> Unit = { _, _ -> },
    onQuickCommand: (String) -> Unit = {},
    onPasteClipboard: () -> Unit,
    onDismissKeyboard: () -> Unit,
    modifier: Modifier = Modifier
) {
    val colors = LocalDingPinColors.current
    var showMoreShortcuts by rememberSaveable { mutableStateOf(false) }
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
                    onClick = onDismissKeyboard,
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
