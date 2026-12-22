package app.dingpin.remote.ui.screens

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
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
import androidx.compose.material.icons.rounded.Visibility
import androidx.compose.material.icons.rounded.VisibilityOff
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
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
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.dingpin.remote.ui.theme.BrushedReelBackdrop
import app.dingpin.remote.ui.theme.BrushedReelTokens
import app.dingpin.remote.ui.theme.LocalDingPinColors
import app.dingpin.remote.ui.theme.PrismBrandMark
import ren.onekb.openuu.OpenUUViewModel
import ren.onekb.openuu.tr

@Composable
fun MobileLoginGateScreen(viewModel: OpenUUViewModel) {
    val colors = LocalDingPinColors.current
    val metal = if (colors.isDark) BrushedReelTokens.dark else BrushedReelTokens.light
    val cloud by viewModel.cloudUiState.collectAsState()

    // 0 = Login, 1 = Register (`CLOUD_AUTH_MODE=password`)
    var tabIndex by rememberSaveable { mutableIntStateOf(0) }
    var username by rememberSaveable { mutableStateOf("") }
    var password by rememberSaveable { mutableStateOf("") }
    var confirmPassword by rememberSaveable { mutableStateOf("") }
    var showPassword by rememberSaveable { mutableStateOf(false) }
    var localError by rememberSaveable { mutableStateOf<String?>(null) }

    val canSubmit = username.trim().length >= 4 &&
        (if (tabIndex == 1) password.length in 6..18 && confirmPassword == password else password.length >= 6)

    val serverHost = cloud.config.normalizedUrl
        .removePrefix("https://")
        .removePrefix("http://")
        .ifBlank { "Tally Cloud" }

    Box(modifier = Modifier.fillMaxSize().background(colors.canvas)) {
        BrushedReelBackdrop(modifier = Modifier.fillMaxSize(), isDark = colors.isDark)
        Column(
            modifier = Modifier
                .fillMaxSize()
                .statusBarsPadding()
                .navigationBarsPadding()
                .imePadding()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp, vertical = 28.dp),
            verticalArrangement = Arrangement.spacedBy(18.dp)
        ) {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    PrismBrandMark(size = 30.dp)
                    Text(
                        "Tally",
                        color = colors.ink,
                        fontSize = 20.sp,
                        fontFamily = FontFamily.Serif,
                        fontWeight = FontWeight.Medium
                    )
                    Box(
                        modifier = Modifier
                            .size(6.dp)
                            .background(metal.signal, CircleShape)
                    )
                    Spacer(Modifier.weight(1f))
                    Text(
                        serverHost,
                        color = colors.muted,
                        fontSize = 11.5.sp,
                        fontFamily = FontFamily.Monospace
                    )
                }

                Text(
                    if (tabIndex == 0) tr("cloud.login.title") else "创建 Tally 账号",
                    color = colors.ink,
                    fontSize = 32.sp,
                    fontFamily = FontFamily.Serif,
                    fontWeight = FontWeight.Medium,
                    lineHeight = 36.sp
                )

                Surface(
                    color = colors.subtle,
                    shape = RoundedCornerShape(22.dp),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text(
                        tr("cloud.login.subtitle"),
                        color = metal.label,
                        fontSize = 15.sp,
                        lineHeight = 22.sp,
                        modifier = Modifier.padding(horizontal = 18.dp, vertical = 14.dp)
                    )
                }
            }

            Surface(
                color = colors.surface,
                shape = RoundedCornerShape(24.dp),
                border = BorderStroke(0.6.dp, colors.border),
                shadowElevation = if (colors.isDark) 0.dp else 3.dp,
                modifier = Modifier.fillMaxWidth()
            ) {
                Column(
                    modifier = Modifier.padding(18.dp),
                    verticalArrangement = Arrangement.spacedBy(14.dp)
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        listOf(
                            0 to "登录账号",
                            1 to "注册新账号"
                        ).forEach { (idx, label) ->
                            val selected = tabIndex == idx
                            Surface(
                                onClick = {
                                    tabIndex = idx
                                    localError = null
                                },
                                color = if (selected) colors.azureSoft else colors.recessed,
                                shape = RoundedCornerShape(9.dp),
                                modifier = Modifier.weight(1f)
                            ) {
                                Box(
                                    modifier = Modifier.padding(vertical = 10.dp),
                                    contentAlignment = Alignment.Center
                                ) {
                                    Text(
                                        label,
                                        color = if (selected) colors.azure else colors.muted,
                                        fontSize = 13.sp,
                                        fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium
                                    )
                                }
                            }
                        }
                    }

                    OutlinedTextField(
                        value = username,
                        onValueChange = {
                            username = it
                            localError = null
                        },
                        label = { Text("用户名（4-32 位字母/数字/下划线）") },
                        singleLine = true,
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Ascii),
                        modifier = Modifier.fillMaxWidth()
                    )

                    OutlinedTextField(
                        value = password,
                        onValueChange = {
                            password = it
                            localError = null
                        },
                        label = { Text(if (tabIndex == 1) "密码（6-18 位字符）" else "密码（至少 6 位）") },
                        singleLine = true,
                        visualTransformation = if (showPassword) VisualTransformation.None else PasswordVisualTransformation(),
                        trailingIcon = {
                            IconButton(onClick = { showPassword = !showPassword }) {
                                Icon(
                                    if (showPassword) Icons.Rounded.VisibilityOff else Icons.Rounded.Visibility,
                                    contentDescription = if (showPassword) "隐藏密码" else "显示密码",
                                    tint = colors.muted
                                )
                            }
                        },
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password),
                        modifier = Modifier.fillMaxWidth()
                    )

                    if (tabIndex == 1) {
                        OutlinedTextField(
                            value = confirmPassword,
                            onValueChange = {
                                confirmPassword = it
                                localError = null
                            },
                            label = { Text("确认密码") },
                            singleLine = true,
                            visualTransformation = if (showPassword) VisualTransformation.None else PasswordVisualTransformation(),
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password),
                            modifier = Modifier.fillMaxWidth()
                        )
                    }

                    val shownError = localError ?: cloud.errorMessage
                    shownError?.takeIf { it.isNotBlank() }?.let { err ->
                        Surface(
                            color = colors.vermilionSoft,
                            shape = RoundedCornerShape(8.dp),
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            Text(
                                err,
                                color = colors.vermilion,
                                fontSize = 12.sp,
                                modifier = Modifier.padding(10.dp)
                            )
                        }
                    }

                    Button(
                        onClick = {
                            if (tabIndex == 1 && confirmPassword != password) {
                                localError = "两次输入的密码不一致"
                                return@Button
                            }
                            localError = null
                            if (tabIndex == 1) {
                                viewModel.cloudAccount.registerAsync(username, password)
                            } else {
                                viewModel.cloudAccount.loginAsync(username, password)
                            }
                        },
                        enabled = canSubmit && !cloud.isBusy,
                        colors = ButtonDefaults.buttonColors(
                            containerColor = colors.azure,
                            contentColor = colors.ctaInk
                        ),
                        shape = RoundedCornerShape(11.dp),
                        modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp)
                    ) {
                        if (cloud.isBusy) {
                            CircularProgressIndicator(
                                color = colors.ctaInk,
                                strokeWidth = 2.dp,
                                modifier = Modifier.size(18.dp)
                            )
                            Spacer(Modifier.size(8.dp))
                        }
                        Text(
                            if (tabIndex == 1) "注册并进入工作台" else tr("cloud.login.submit"),
                            fontSize = 14.sp,
                            fontWeight = FontWeight.SemiBold
                        )
                    }

                    Text(
                        "与 macOS / Windows / iOS 共用同一 Tally Cloud 账号，Pro 会员与中继线路自动同步。",
                        color = colors.muted,
                        fontSize = 11.5.sp
                    )
                }
            }
        }
    }
}
