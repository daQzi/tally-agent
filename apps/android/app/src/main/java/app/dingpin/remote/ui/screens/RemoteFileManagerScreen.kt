package app.dingpin.remote.ui.screens

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.KeyboardArrowUp
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.UploadFile
import androidx.compose.material.icons.rounded.VerticalAlignBottom
import androidx.compose.material.icons.rounded.Warning
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.dingpin.remote.ui.theme.LocalDingPinColors
import java.text.DateFormat
import java.util.Date
import ren.onekb.openuu.L10n
import ren.onekb.openuu.OpenUUViewModel
import ren.onekb.openuu.RemoteFsEntry
import ren.onekb.openuu.tr

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RemoteFileManagerSheetContent(
    viewModel: OpenUUViewModel,
    onClose: () -> Unit
) {
    val colors = LocalDingPinColors.current
    val currentPath by viewModel.remoteFsPath.collectAsState()
    val parentPath by viewModel.remoteFsParentPath.collectAsState()
    val entries by viewModel.remoteFsEntries.collectAsState()
    val loading by viewModel.remoteFsLoading.collectAsState()
    val error by viewModel.remoteFsError.collectAsState()
    val transferLabel by viewModel.remoteFsTransferLabel.collectAsState()
    val transferProgress by viewModel.remoteFsTransferProgress.collectAsState()

    var showNewFolderDialog by remember { mutableStateOf(false) }
    var newFolderName by remember { mutableStateOf("") }
    var renameTarget by remember { mutableStateOf<RemoteFsEntry?>(null) }
    var renameInput by remember { mutableStateOf("") }
    var deleteTarget by remember { mutableStateOf<RemoteFsEntry?>(null) }
    var pendingDownloadEntry by remember { mutableStateOf<RemoteFsEntry?>(null) }

    val uploadLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocument()
    ) { uri ->
        if (uri != null) {
            viewModel.uploadUriToRemote(uri)
        }
    }

    val downloadLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.CreateDocument("*/*")
    ) { uri ->
        val entry = pendingDownloadEntry
        pendingDownloadEntry = null
        if (uri != null && entry != null) {
            viewModel.downloadRemoteFileToUri(entry, uri)
        }
    }

    LaunchedEffect(Unit) {
        viewModel.listRemoteDirectory(currentPath)
    }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .fillMaxHeight(0.90f)
            .background(colors.canvas)
            .navigationBarsPadding()
    ) {
        // Header
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .background(colors.surface)
                .padding(horizontal = 12.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = tr("mobile.remote.files"),
                    color = colors.ink,
                    fontSize = 15.sp,
                    fontWeight = FontWeight.SemiBold
                )
                Text(
                    text = currentPath.ifBlank { "~" },
                    color = colors.muted,
                    fontSize = 11.sp,
                    fontFamily = FontFamily.Monospace,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
            IconButton(
                onClick = { uploadLauncher.launch(arrayOf("*/*")) },
                modifier = Modifier.size(36.dp)
            ) {
                Icon(Icons.Rounded.UploadFile, contentDescription = tr("mobile.files.upload"), tint = colors.ink, modifier = Modifier.size(19.dp))
            }
            IconButton(
                onClick = {
                    newFolderName = ""
                    showNewFolderDialog = true
                },
                modifier = Modifier.size(36.dp)
            ) {
                Icon(Icons.Rounded.Add, contentDescription = tr("mobile.files.new_folder"), tint = colors.ink, modifier = Modifier.size(20.dp))
            }
            IconButton(
                onClick = { viewModel.listRemoteDirectory(currentPath) },
                modifier = Modifier.size(36.dp)
            ) {
                Icon(Icons.Rounded.Refresh, contentDescription = tr("btn.refresh"), tint = colors.ink, modifier = Modifier.size(18.dp))
            }
            IconButton(onClick = onClose, modifier = Modifier.size(36.dp)) {
                Icon(Icons.Rounded.Close, contentDescription = tr("btn.close"), tint = colors.ink, modifier = Modifier.size(18.dp))
            }
        }
        HorizontalDivider(thickness = 0.5.dp, color = colors.border)

        if (!transferLabel.isNullOrBlank()) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(colors.surface)
                    .padding(horizontal = 14.dp, vertical = 8.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                    Text(transferLabel.orEmpty(), color = colors.ink, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                    Text("${(transferProgress * 100).toInt()}%", color = colors.azure, fontSize = 11.5.sp, fontFamily = FontFamily.Monospace, fontWeight = FontWeight.SemiBold)
                }
                LinearProgressIndicator(
                    progress = { transferProgress.coerceIn(0f, 1f) },
                    modifier = Modifier.fillMaxWidth().height(4.dp),
                    color = colors.azure,
                    trackColor = colors.border
                )
            }
            HorizontalDivider(thickness = 0.5.dp, color = colors.border)
        }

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
            }
        }

        PullToRefreshBox(
            isRefreshing = loading,
            onRefresh = { viewModel.listRemoteDirectory(currentPath) },
            modifier = Modifier.weight(1f).fillMaxWidth()
        ) {
            LazyColumn(
                modifier = Modifier.fillMaxSize(),
                contentPadding = PaddingValues(vertical = 4.dp)
            ) {
                if (parentPath.isNotBlank()) {
                    item(key = "parent_dir") {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clickable { viewModel.listRemoteDirectory(parentPath) }
                                .background(colors.surface)
                                .padding(horizontal = 14.dp, vertical = 12.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            Icon(Icons.Rounded.KeyboardArrowUp, contentDescription = null, tint = colors.azure, modifier = Modifier.size(20.dp))
                            Text(tr("mobile.files.parent"), color = colors.azure, fontSize = 14.sp, fontWeight = FontWeight.Medium)
                        }
                        HorizontalDivider(thickness = 0.5.dp, color = colors.border)
                    }
                }

                if (loading && entries.isEmpty()) {
                    item(key = "loading") {
                        Row(
                            modifier = Modifier.fillMaxWidth().padding(24.dp),
                            horizontalArrangement = Arrangement.Center,
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp, color = colors.azure)
                            Spacer(Modifier.size(10.dp))
                            Text(tr("mobile.files.loading"), color = colors.muted, fontSize = 13.sp)
                        }
                    }
                } else if (entries.isEmpty()) {
                    item(key = "empty") {
                        Box(modifier = Modifier.fillMaxWidth().padding(32.dp), contentAlignment = Alignment.Center) {
                            Text(tr("mobile.files.empty"), color = colors.muted, fontSize = 13.sp)
                        }
                    }
                } else {
                    items(entries, key = { it.path }) { entry ->
                        var menuOpen by remember(entry.path) { mutableStateOf(false) }
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .background(colors.surface)
                                .clickable {
                                    if (entry.isDir) {
                                        viewModel.listRemoteDirectory(entry.path)
                                    } else {
                                        pendingDownloadEntry = entry
                                        downloadLauncher.launch(entry.name)
                                    }
                                }
                                .padding(start = 14.dp, end = 6.dp, top = 10.dp, bottom = 10.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            Surface(
                                shape = RoundedCornerShape(7.dp),
                                color = if (entry.isDir) colors.azureSoft else colors.canvas,
                                modifier = Modifier.size(32.dp)
                            ) {
                                Box(contentAlignment = Alignment.Center) {
                                    Icon(
                                        if (entry.isDir) Icons.AutoMirrored.Rounded.KeyboardArrowRight else Icons.Rounded.VerticalAlignBottom,
                                        contentDescription = null,
                                        tint = if (entry.isDir) colors.azure else colors.muted,
                                        modifier = Modifier.size(16.dp)
                                    )
                                }
                            }
                            Column(modifier = Modifier.weight(1f)) {
                                Text(
                                    text = entry.name,
                                    color = colors.ink,
                                    fontSize = 14.sp,
                                    fontWeight = if (entry.isDir) FontWeight.Medium else FontWeight.Normal,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                                val meta = buildString {
                                    if (!entry.isDir) append(formatFileBytes(entry.size))
                                    if (entry.modifiedMs > 0L) {
                                        if (isNotEmpty()) append(" · ")
                                        append(DateFormat.getDateTimeInstance(DateFormat.SHORT, DateFormat.SHORT).format(Date(entry.modifiedMs)))
                                    }
                                }
                                if (meta.isNotEmpty()) {
                                    Text(meta, color = colors.muted, fontSize = 11.sp, fontFamily = FontFamily.Monospace, maxLines = 1)
                                }
                            }
                            Box {
                                IconButton(onClick = { menuOpen = true }, modifier = Modifier.size(34.dp)) {
                                    Icon(Icons.Rounded.MoreHoriz, contentDescription = null, tint = colors.muted, modifier = Modifier.size(18.dp))
                                }
                                DropdownMenu(expanded = menuOpen, onDismissRequest = { menuOpen = false }) {
                                    if (!entry.isDir) {
                                        DropdownMenuItem(
                                            text = { Text(tr("mobile.files.download")) },
                                            onClick = {
                                                menuOpen = false
                                                pendingDownloadEntry = entry
                                                downloadLauncher.launch(entry.name)
                                            }
                                        )
                                    }
                                    DropdownMenuItem(
                                        text = { Text(tr("mobile.files.rename")) },
                                        onClick = {
                                            menuOpen = false
                                            renameTarget = entry
                                            renameInput = entry.name
                                        }
                                    )
                                    DropdownMenuItem(
                                        text = { Text(tr("mobile.files.delete"), color = colors.vermilion) },
                                        onClick = {
                                            menuOpen = false
                                            deleteTarget = entry
                                        }
                                    )
                                }
                            }
                        }
                        HorizontalDivider(thickness = 0.5.dp, color = colors.border)
                    }
                }
            }
        }
    }

    if (showNewFolderDialog) {
        AlertDialog(
            onDismissRequest = { showNewFolderDialog = false },
            title = { Text(tr("mobile.files.new_folder")) },
            text = {
                OutlinedTextField(
                    value = newFolderName,
                    onValueChange = { newFolderName = it },
                    singleLine = true,
                    placeholder = { Text(tr("mobile.files.new_folder_placeholder")) }
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    viewModel.createRemoteFolder(newFolderName)
                    showNewFolderDialog = false
                }) { Text(tr("mobile.files.create")) }
            },
            dismissButton = {
                TextButton(onClick = { showNewFolderDialog = false }) { Text(tr("btn.cancel")) }
            }
        )
    }

    renameTarget?.let { target ->
        AlertDialog(
            onDismissRequest = { renameTarget = null },
            title = { Text(tr("mobile.files.rename")) },
            text = {
                OutlinedTextField(
                    value = renameInput,
                    onValueChange = { renameInput = it },
                    singleLine = true
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    viewModel.renameRemoteEntry(target, renameInput)
                    renameTarget = null
                }) { Text(tr("mobile.files.rename")) }
            },
            dismissButton = {
                TextButton(onClick = { renameTarget = null }) { Text(tr("btn.cancel")) }
            }
        )
    }

    deleteTarget?.let { target ->
        AlertDialog(
            onDismissRequest = { deleteTarget = null },
            title = { Text(tr("mobile.files.delete")) },
            text = { Text(L10n.t("mobile.files.delete_confirm").replace("%@", target.name)) },
            confirmButton = {
                TextButton(onClick = {
                    viewModel.deleteRemoteEntry(target)
                    deleteTarget = null
                }) { Text(tr("mobile.files.delete"), color = colors.vermilion) }
            },
            dismissButton = {
                TextButton(onClick = { deleteTarget = null }) { Text(tr("btn.cancel")) }
            }
        )
    }
}

private fun formatFileBytes(bytes: Long): String {
    if (bytes < 1024L) return "$bytes B"
    val kb = bytes / 1024.0
    if (kb < 1024.0) return String.format("%.1f KB", kb)
    val mb = kb / 1024.0
    if (mb < 1024.0) return String.format("%.1f MB", mb)
    return String.format("%.2f GB", mb / 1024.0)
}
