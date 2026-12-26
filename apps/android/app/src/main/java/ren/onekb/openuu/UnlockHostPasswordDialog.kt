package ren.onekb.openuu

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

@Composable
internal fun UnlockHostPasswordDialog(
    hostName: String,
    biometricAvailable: Boolean,
    hasSavedCredential: Boolean,
    isUnlocking: Boolean,
    feedback: String?,
    onDismiss: () -> Unit,
    onSubmit: (password: String, saveForBiometric: Boolean) -> Unit,
    onWakeOnly: () -> Unit,
    onClearSaved: () -> Unit
) {
    var password by remember { mutableStateOf("") }
    var showPassword by remember { mutableStateOf(false) }
    var saveForBiometric by remember(biometricAvailable) { mutableStateOf(biometricAvailable) }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = {
            Text(
                text = "解锁电脑${if (hostName.isNotBlank()) " · $hostName" else ""}",
                fontSize = 16.sp,
                fontWeight = FontWeight.SemiBold
            )
        },
        text = {
            Column(
                modifier = Modifier.fillMaxWidth(),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Text(
                    text = "输入电脑的系统锁屏/开机密码。密码仅经端到端加密 P2P 直传电脑，绝不上传云端。",
                    fontSize = 12.sp,
                    lineHeight = 17.sp,
                    color = Color(0xFF8A8A96)
                )

                OutlinedTextField(
                    value = password,
                    onValueChange = { password = it },
                    modifier = Modifier.fillMaxWidth(),
                    singleLine = true,
                    label = { Text("电脑锁屏密码") },
                    visualTransformation = if (showPassword) VisualTransformation.None else PasswordVisualTransformation(),
                    keyboardOptions = KeyboardOptions(
                        keyboardType = KeyboardType.Password,
                        imeAction = ImeAction.Done
                    ),
                    keyboardActions = KeyboardActions(
                        onDone = {
                            if (password.isNotEmpty() && !isUnlocking) {
                                onSubmit(password, biometricAvailable && saveForBiometric)
                            }
                        }
                    ),
                    trailingIcon = {
                        TextButton(onClick = { showPassword = !showPassword }) {
                            Text(if (showPassword) "隐藏" else "显示", fontSize = 12.sp)
                        }
                    }
                )

                if (biometricAvailable) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable { saveForBiometric = !saveForBiometric },
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        Checkbox(
                            checked = saveForBiometric,
                            onCheckedChange = { saveForBiometric = it }
                        )
                        Column(modifier = Modifier.weight(1f)) {
                            Text(
                                text = "解锁成功后开启指纹 / 面容一键解锁",
                                fontSize = 12.5.sp,
                                fontWeight = FontWeight.Medium
                            )
                            Text(
                                text = "使用手机 Android Keystore 硬件加密本地保存，仅在验证指纹后使用",
                                fontSize = 11.sp,
                                lineHeight = 15.sp,
                                color = Color(0xFF8A8A96)
                            )
                        }
                    }
                }

                if (!feedback.isNullOrBlank()) {
                    Surface(
                        color = Color(0x1AE5383B),
                        shape = RoundedCornerShape(8.dp),
                        border = BorderStroke(0.6.dp, Color(0x55E5383B)),
                        modifier = Modifier.fillMaxWidth()
                    ) {
                        Text(
                            text = feedback,
                            color = Color(0xFFD9383A),
                            fontSize = 11.5.sp,
                            lineHeight = 16.sp,
                            modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp)
                        )
                    }
                }

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    TextButton(onClick = onWakeOnly) {
                        Text("仅唤醒屏幕", fontSize = 12.sp)
                    }
                    if (hasSavedCredential) {
                        TextButton(onClick = onClearSaved) {
                            Text("清除已存指纹", fontSize = 12.sp, color = Color(0xFFD9383A))
                        }
                    }
                }
            }
        },
        confirmButton = {
            Button(
                enabled = password.isNotEmpty() && !isUnlocking,
                onClick = { onSubmit(password, biometricAvailable && saveForBiometric) }
            ) {
                Text(if (isUnlocking) "解锁中…" else "立即解锁")
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) {
                Text("取消")
            }
        }
    )
}
