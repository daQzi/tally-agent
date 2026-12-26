package app.dingpin.remote.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Bolt
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material.icons.rounded.Person
import androidx.compose.material.icons.rounded.Visibility
import androidx.compose.material.icons.rounded.VisibilityOff
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.dingpin.remote.ui.components.FlightDeckPolarDialBackdrop
import app.dingpin.remote.ui.components.FlightDeckPrimaryButton
import app.dingpin.remote.ui.components.FlightDeckRisingSheet
import app.dingpin.remote.ui.components.FlightDeckStageSurface
import app.dingpin.remote.ui.components.FlightDeckStatePill
import app.dingpin.remote.ui.components.FlightDeckStateTone
import app.dingpin.remote.ui.components.FlightDeckTextField
import app.dingpin.remote.ui.theme.LocalDingPinColors
import app.dingpin.remote.ui.theme.PrismBrandMark
import ren.onekb.openuu.L10n
import ren.onekb.openuu.OpenUUViewModel
import ren.onekb.openuu.tr

/**
 * Flight Deck Login Gate (DESIGN.md):
 * - Near-black cockpit stage (#1C1C1E -> #262436) with subtle polar hairline instrument & live pill.
 * - Rising 28dp white/dark-panel auth sheet with clean capsule mode switch, hairline fields,
 *   and crisp 0.97 spring press CTA.
 */
@Composable
fun MobileLoginGateScreen(viewModel: OpenUUViewModel) {
    val colors = LocalDingPinColors.current
    val cloud by viewModel.cloudUiState.collectAsState()

    var tabIndex by rememberSaveable { mutableIntStateOf(0) }
    var username by rememberSaveable { mutableStateOf("") }
    var password by rememberSaveable { mutableStateOf("") }
    var confirmPassword by rememberSaveable { mutableStateOf("") }
    var showPassword by rememberSaveable { mutableStateOf(false) }
    var localError by rememberSaveable { mutableStateOf<String?>(null) }

    val canSubmit = username.trim().length >= 4 &&
        (if (tabIndex == 1) password.length in 6..18 && confirmPassword == password else password.length >= 6)

    FlightDeckStageSurface(modifier = Modifier.fillMaxSize()) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .statusBarsPadding()
                .imePadding()
                .verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.SpaceBetween
        ) {
            // Cockpit Stage Hero (~36% height)
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(216.dp)
            ) {
                FlightDeckPolarDialBackdrop(
                    active = true,
                    accentColor = colors.stateOk,
                    modifier = Modifier.fillMaxSize()
                )
                Column(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(horizontal = 20.dp, vertical = 18.dp),
                    verticalArrangement = Arrangement.SpaceBetween
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            Box(
                                modifier = Modifier
                                    .size(32.dp)
                                    .clip(RoundedCornerShape(9.dp))
                                    .background(colors.surface)
                                    .border(0.6.dp, colors.border, RoundedCornerShape(9.dp)),
                                contentAlignment = Alignment.Center
                            ) {
                                PrismBrandMark(size = 20.dp)
                            }
                            Text(
                                text = "TALLY AGENT · CLOUD",
                                color = colors.tertiary,
                                fontSize = 10.sp,
                                fontWeight = FontWeight.Medium,
                                letterSpacing = 0.8.sp
                            )
                        }
                        FlightDeckStatePill(
                            text = "Online",
                            tone = FlightDeckStateTone.OK
                        )
                    }

                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(
                            text = tr("app.tagline"),
                            color = colors.ink,
                            fontSize = 26.sp,
                            fontWeight = FontWeight.Bold,
                            lineHeight = 32.sp,
                            letterSpacing = (-0.4).sp
                        )
                        Text(
                            text = tr("mobile.login.subtitle_clean"),
                            color = colors.muted,
                            fontSize = 13.sp,
                            lineHeight = 18.sp
                        )
                    }
                }
            }

            // Rising 28dp Sheet
            FlightDeckRisingSheet(
                title = tr(if (tabIndex == 1) "mobile.login.tab_register" else "mobile.login.tab_login"),
                meta = "Tally Cloud",
                modifier = Modifier.weight(1f, fill = false)
            ) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .navigationBarsPadding()
                        .padding(horizontal = 16.dp)
                        .padding(top = 4.dp, bottom = 24.dp),
                    verticalArrangement = Arrangement.spacedBy(14.dp)
                ) {
                    // Clean capsule segmented switcher
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(CircleShape)
                            .background(colors.tabWell)
                            .padding(3.dp)
                    ) {
                        listOf(
                            0 to tr("mobile.login.tab_login"),
                            1 to tr("mobile.login.tab_register")
                        ).forEach { (idx, label) ->
                            val selected = tabIndex == idx
                            Box(
                                modifier = Modifier
                                    .weight(1f)
                                    .clip(CircleShape)
                                    .background(if (selected) colors.surface else Color.Transparent)
                                    .clickable {
                                        tabIndex = idx
                                        localError = null
                                    }
                                    .padding(vertical = 9.dp),
                                contentAlignment = Alignment.Center
                            ) {
                                Text(
                                    text = label,
                                    color = if (selected) colors.ink else colors.muted,
                                    fontSize = 13.5.sp,
                                    fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium
                                )
                            }
                        }
                    }

                    FlightDeckTextField(
                        value = username,
                        onValueChange = {
                            username = it
                            localError = null
                        },
                        label = tr("mobile.login.username"),
                        placeholder = "4-32 位字母 / 数字 / 下划线",
                        leadingIcon = Icons.Rounded.Person,
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Ascii)
                    )

                    FlightDeckTextField(
                        value = password,
                        onValueChange = {
                            password = it
                            localError = null
                        },
                        label = tr("mobile.login.password"),
                        placeholder = if (tabIndex == 1) "6-18 位字符" else "输入密码",
                        leadingIcon = Icons.Rounded.Lock,
                        visualTransformation = if (showPassword) VisualTransformation.None else PasswordVisualTransformation(),
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password),
                        trailing = {
                            IconButton(
                                onClick = { showPassword = !showPassword },
                                modifier = Modifier.size(28.dp)
                            ) {
                                Icon(
                                    if (showPassword) Icons.Rounded.VisibilityOff else Icons.Rounded.Visibility,
                                    contentDescription = null,
                                    tint = colors.muted,
                                    modifier = Modifier.size(18.dp)
                                )
                            }
                        }
                    )

                    if (tabIndex == 1) {
                        FlightDeckTextField(
                            value = confirmPassword,
                            onValueChange = {
                                confirmPassword = it
                                localError = null
                            },
                            label = tr("mobile.login.confirm_password"),
                            placeholder = "再次输入密码",
                            leadingIcon = Icons.Rounded.Lock,
                            visualTransformation = if (showPassword) VisualTransformation.None else PasswordVisualTransformation(),
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password)
                        )
                    }

                    val shownError = localError ?: cloud.errorMessage
                    shownError?.takeIf { it.isNotBlank() }?.let { err ->
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(12.dp))
                                .background(colors.vermilionSoft)
                                .padding(horizontal = 12.dp, vertical = 10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Box(
                                modifier = Modifier
                                    .size(7.dp)
                                    .clip(CircleShape)
                                    .background(colors.stateAlert)
                            )
                            Text(
                                text = err,
                                color = colors.stateAlert,
                                fontSize = 12.5.sp,
                                fontWeight = FontWeight.Medium
                            )
                        }
                    }

                    Spacer(Modifier.height(2.dp))

                    FlightDeckPrimaryButton(
                        text = tr(if (tabIndex == 1) "mobile.login.submit_register" else "mobile.login.submit_login"),
                        icon = Icons.Rounded.Bolt,
                        enabled = canSubmit && !cloud.isBusy,
                        loading = cloud.isBusy,
                        onClick = {
                            if (tabIndex == 1 && confirmPassword != password) {
                                localError = L10n.t("mobile.login.password_mismatch")
                                return@FlightDeckPrimaryButton
                            }
                            localError = null
                            if (tabIndex == 1) {
                                viewModel.cloudAccount.registerAsync(username, password)
                            } else {
                                viewModel.cloudAccount.loginAsync(username, password)
                            }
                        }
                    )
                }
            }
        }
    }
}
