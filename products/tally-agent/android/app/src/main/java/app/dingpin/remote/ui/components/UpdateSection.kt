package app.dingpin.remote.ui.components

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.dingpin.remote.core.update.AppUpdater
import app.dingpin.remote.core.update.UpdateUiState
import app.dingpin.remote.ui.theme.DingPinColors
import java.io.File
import ren.onekb.openuu.tr

@Composable
fun UpdateSection(
    updateChannel: String,
    updateState: UpdateUiState,
    colors: DingPinColors,
    onSelectChannel: (String) -> Unit,
    onCheckForUpdates: () -> Unit,
    onDownloadAndInstall: () -> Unit,
    onInstallApk: (File) -> Unit,
    onVersionTap: () -> Unit,
    modifier: Modifier = Modifier
) {
    val context = LocalContext.current
    val currentVer = AppUpdater.currentVersion()
    val isBusy = updateState is UpdateUiState.Checking ||
        updateState is UpdateUiState.Downloading ||
        updateState is UpdateUiState.Verifying

    Column(
        modifier = modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                text = tr("update.section_title"),
                color = colors.ink,
                fontSize = 13.sp,
                fontWeight = FontWeight.Medium,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
            Spacer(Modifier.width(8.dp))
            Text(
                text = tr("update.current_version", currentVer),
                color = colors.muted,
                fontSize = 11.5.sp,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f, fill = false)
                    .clickable(indication = null, interactionSource = null, onClick = onVersionTap)
                    .padding(vertical = 10.dp)
            )
        }

        Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
            Text(
                text = tr("update.channel_title"),
                color = colors.muted,
                fontSize = 11.5.sp
            )
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(10.dp))
                    .background(colors.subtle)
                    .padding(3.dp),
                horizontalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                listOf(
                    "stable" to tr("update.channel_stable"),
                    "beta" to tr("update.channel_beta")
                ).forEach { (key, label) ->
                    val selected = AppUpdater.normalizeChannel(updateChannel) == key
                    Surface(
                        onClick = { if (!isBusy) onSelectChannel(key) },
                        color = if (selected) colors.surface else Color.Transparent,
                        shape = RoundedCornerShape(8.dp),
                        border = if (selected) BorderStroke(0.75.dp, colors.border) else null,
                        modifier = Modifier.weight(1f)
                    ) {
                        Box(
                            modifier = Modifier.padding(vertical = 7.dp),
                            contentAlignment = Alignment.Center
                        ) {
                            Text(
                                text = label,
                                color = if (selected) colors.ink else colors.muted,
                                fontSize = 12.sp,
                                fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal
                            )
                        }
                    }
                }
            }
        }

        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            OutlinedButton(
                onClick = onCheckForUpdates,
                enabled = !isBusy,
                shape = RoundedCornerShape(10.dp),
                border = BorderStroke(1.dp, colors.border),
                modifier = Modifier.weight(1f)
            ) {
                if (updateState is UpdateUiState.Checking) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(14.dp),
                        strokeWidth = 2.dp,
                        color = colors.azure
                    )
                    Spacer(Modifier.width(6.dp))
                }
                Text(
                    text = if (updateState is UpdateUiState.Checking) {
                        tr("update.checking")
                    } else {
                        tr("update.check_button")
                    },
                    color = colors.ink,
                    fontSize = 12.5.sp,
                    fontWeight = FontWeight.Medium
                )
            }

            if (updateState is UpdateUiState.Available) {
                Button(
                    onClick = onDownloadAndInstall,
                    shape = RoundedCornerShape(10.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = colors.ctaStart,
                        contentColor = colors.ctaInk
                    ),
                    modifier = Modifier.weight(1f)
                ) {
                    Text(
                        text = tr("update.download_install"),
                        fontSize = 12.5.sp,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            } else if (updateState is UpdateUiState.ReadyToInstall) {
                Button(
                    onClick = { onInstallApk(updateState.apkFile) },
                    shape = RoundedCornerShape(10.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = colors.emerald,
                        contentColor = if (colors.isDark) Color(0xFF06210E) else Color.White
                    ),
                    modifier = Modifier.weight(1f)
                ) {
                    Text(
                        text = tr("update.ready_install"),
                        fontSize = 12.5.sp,
                        fontWeight = FontWeight.SemiBold
                    )
                }
            }
        }

        when (updateState) {
            is UpdateUiState.Idle -> Unit
            is UpdateUiState.Checking -> Unit
            is UpdateUiState.UpToDate -> {
                Text(
                    text = tr("update.up_to_date", updateState.currentVersion),
                    color = colors.emerald,
                    fontSize = 12.sp
                )
            }
            is UpdateUiState.Available -> {
                Text(
                    text = tr("update.available", "v${updateState.release.version}"),
                    color = colors.azure,
                    fontSize = 12.sp,
                    fontWeight = FontWeight.Medium
                )
            }
            is UpdateUiState.Downloading -> {
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(
                        text = tr("update.downloading", "${updateState.progressPercent}%"),
                        color = colors.azure,
                        fontSize = 12.sp
                    )
                    LinearProgressIndicator(
                        progress = { updateState.progressPercent / 100f },
                        modifier = Modifier.fillMaxWidth(),
                        color = colors.azure
                    )
                }
            }
            is UpdateUiState.Verifying -> {
                Text(
                    text = tr("update.verifying"),
                    color = colors.azure,
                    fontSize = 12.sp
                )
            }
            is UpdateUiState.ReadyToInstall -> {
                Text(
                    text = "${tr("update.ready_install")} (v${updateState.release.version})",
                    color = colors.emerald,
                    fontSize = 12.sp
                )
            }
            is UpdateUiState.Failed -> {
                Text(
                    text = tr("update.failed", updateState.message),
                    color = colors.vermilion,
                    fontSize = 12.sp
                )
            }
        }

        val releaseUrl = when (updateState) {
            is UpdateUiState.Available -> updateState.release.htmlUrl
            is UpdateUiState.ReadyToInstall -> updateState.release.htmlUrl
            else -> AppUpdater.RELEASES_PAGE_URL
        }
        TextButton(
            onClick = {
                runCatching {
                    context.startActivity(
                        Intent(Intent.ACTION_VIEW, Uri.parse(releaseUrl))
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    )
                }
            },
            modifier = Modifier.align(Alignment.End)
        ) {
            Text(
                text = tr("update.open_releases"),
                color = colors.azure,
                fontSize = 12.sp
            )
        }
    }
}
