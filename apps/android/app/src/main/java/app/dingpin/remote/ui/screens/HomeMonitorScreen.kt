package app.dingpin.remote.ui.screens

import android.graphics.BitmapFactory
import android.util.Base64
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items as listItems
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Bolt
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.DesktopMac
import androidx.compose.material.icons.rounded.GridView
import androidx.compose.material.icons.rounded.NotificationsNone
import androidx.compose.material.icons.rounded.PowerSettingsNew
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material.icons.rounded.Visibility
import androidx.compose.material.icons.rounded.VisibilityOff
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.dingpin.remote.core.protocol.CompanionPinSummary
import app.dingpin.remote.core.protocol.RemotePinThumbnail
import app.dingpin.remote.ui.components.stripMarkdownForPreview
import app.dingpin.remote.ui.theme.DingPinColors
import app.dingpin.remote.ui.theme.BrushedReelBackdrop
import app.dingpin.remote.ui.theme.BrushedReelTokens
import app.dingpin.remote.ui.theme.LocalDingPinColors
import app.dingpin.remote.ui.theme.PrismBrandMark
import ren.onekb.openuu.DingPinCandidateWindow
import ren.onekb.openuu.DingPinWatchRuleState
import ren.onekb.openuu.OpenUUViewModel
import ren.onekb.openuu.tr

private enum class WorkbenchBottomTab {
    WATCH,
    APPS,
    DEVICE,
    SETTINGS
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun HomeMonitorScreen(viewModel: OpenUUViewModel, isActive: Boolean) {
    val colors = LocalDingPinColors.current
    val hostName by viewModel.hostName.collectAsState()
    val linkQuality by viewModel.linkQuality.collectAsState()
    val allowControl by viewModel.allowControl.collectAsState()
    val searchQuery by viewModel.searchQuery.collectAsState()
    var appsSearchQuery by rememberSaveable { mutableStateOf("") }
    val watchedPins by viewModel.watchedPins.collectAsState()
    val followStatuses by viewModel.follows.collectAsState()
    val localTasks = followStatuses.orEmpty().filter { it.matches(searchQuery) }
    val apps by viewModel.remoteApps.collectAsState()
    var showInstalled by rememberSaveable(appsSearchQuery) { mutableStateOf(appsSearchQuery.isNotBlank()) }
    val allComputerApps = remember(apps, allowControl, appsSearchQuery) {
        val q = appsSearchQuery.trim()
        apps.filter { app ->
            (allowControl || app.windows.isNotEmpty()) &&
                (q.isEmpty() || app.name.contains(q, true) || app.bundleId.contains(q, true) || app.windows.any { it.title.contains(q, true) })
        }
    }
    val watchedBundles = remember(watchedPins) { watchedPins.map { it.bundleID.lowercase() }.toSet() }
    val pinThumbnails by viewModel.pinThumbnails.collectAsState()
    val rules by viewModel.watchRules.collectAsState()
    val devices by viewModel.deviceBook.collectAsState()
    val privacyCurtainEnabled by viewModel.privacyCurtainEnabled.collectAsState()
    val privacyLockOnExit by viewModel.privacyLockOnExit.collectAsState()
    val candidateWindows by viewModel.candidateWindows.collectAsState()
    val isLoadingCandidates by viewModel.isLoadingCandidates.collectAsState()
    val hostScreenLocked by viewModel.hostScreenLocked.collectAsState()
    val keepAwakeActive by viewModel.keepAwakeActive.collectAsState()

    var activeTab by rememberSaveable { mutableStateOf(WorkbenchBottomTab.WATCH) }
    var showNewPinSheet by rememberSaveable { mutableStateOf(false) }
    var showDisconnectConfirm by rememberSaveable { mutableStateOf(false) }
    var switchHostId by remember { mutableStateOf<String?>(null) }
    devices.firstOrNull { it.id == switchHostId }?.let { device ->
        AlertDialog(onDismissRequest = { switchHostId = null },
            title = { Text(tr("workspace.switch_host") + " · " + device.displayAlias) },
            text = { Text(tr("home.disconnect_confirm_msg")) },
            confirmButton = { TextButton(onClick = {
                switchHostId = null
                viewModel.disconnect()
                viewModel.connectToDeviceBookEntry(device)
            }) { Text(tr("workspace.switch_host")) } },
            dismissButton = { TextButton(onClick = { switchHostId = null }) { Text(tr("btn.cancel")) } })
    }

    BackHandler(enabled = isActive) {
        if (activeTab == WorkbenchBottomTab.WATCH) showDisconnectConfirm = true
        else activeTab = WorkbenchBottomTab.WATCH
    }

    val filteredPins = remember(watchedPins, searchQuery) {
        val q = searchQuery.trim().lowercase()
        if (q.isEmpty()) {
            watchedPins
        } else {
            watchedPins.filter {
                it.appName.lowercase().contains(q) ||
                    it.title.lowercase().contains(q) ||
                    it.bundleID.lowercase().contains(q)
            }
        }
    }

    val watchedStreamPins = remember(filteredPins, apps, rules) {
        val deduped = filteredPins.groupBy { it.bundleID.lowercase().ifBlank { it.id } }.values.map { group ->
            val app = apps.firstOrNull { it.bundleId.equals(group.first().bundleID, true) }
            val target = app?.let(viewModel::preferredWindow)
            group.firstOrNull { it.windowId?.toInt() == target } ?: group.first()
        }
        deduped.withIndex().sortedWith(compareByDescending<IndexedValue<CompanionPinSummary>> { (_, pin) ->
            val rule = rules[pin.id]
            val hasUnread = pin.unreadAlertCount > 0 || !rule?.live?.bot?.pending.isNullOrEmpty()
            val isActiveTask = pin.isWatching || pin.isListening || !rule?.live?.bot?.id.isNullOrEmpty()
            when {
                hasUnread -> 2
                isActiveTask -> 1
                else -> 0
            }
        }.thenBy { it.index }).map { it.value }
    }

    val linkLabel = run {
        val mode = when (linkQuality.linkMode.lowercase()) {
            "lan" -> tr("link.lan")
            "tailscale" -> tr("link.tailscale")
            "wan_relay", "relay" -> tr("link.relay")
            else -> tr("link.p2p")
        }
        val rtt = if (linkQuality.rttMs > 0) " ${linkQuality.rttMs}ms" else ""
        val ro = if (!allowControl) " ${tr("common.readonly")}" else ""
        "$mode$rtt$ro"
    }
    val hasUnreadAlert = watchedPins.any { it.unreadAlertCount > 0 || !rules[it.id]?.live?.bot?.pending.isNullOrEmpty() }

    Box(Modifier.fillMaxSize().background(colors.canvas)) {
        BrushedReelBackdrop(
            modifier = Modifier.fillMaxSize(),
            isDark = colors.isDark
        )
        Column(Modifier.fillMaxSize().statusBarsPadding()) {
        AnimatedContent(
            targetState = activeTab,
            transitionSpec = { fadeIn(tween(BrushedReelTokens.screenMs)) togetherWith fadeOut(tween(BrushedReelTokens.screenMs)) },
            modifier = Modifier.weight(1f).fillMaxWidth(),
            label = "Workbench tab"
        ) { tab ->
            when (tab) {
                WorkbenchBottomTab.WATCH -> {
                    Column(modifier = Modifier.fillMaxSize()) {
                        WorkbenchHostTopBar(
                            hostName = hostName,
                            linkLabel = linkLabel,
                            linkMode = linkQuality.linkMode,
                            allowControl = allowControl,
                            privacyCurtainEnabled = privacyCurtainEnabled,
                            showAddWindow = false,
                            colors = colors,
                            onBack = { showDisconnectConfirm = true },
                            onAddWindow = {}
                        )
                        if (hostScreenLocked) {
                            HostLockedBanner(colors = colors, onWake = { viewModel.wakeHostDisplay() })
                        }
                        HostSearchRefreshRow(
                            query = searchQuery,
                            placeholder = tr("home.search_pins"),
                            colors = colors,
                            onQueryChange = { viewModel.setSearchQuery(it) },
                            onRefresh = { viewModel.requestDingPinSnapshot(); viewModel.requestHostAppLibrary() }
                        )
                        LazyColumn(
                            modifier = Modifier.weight(1f).fillMaxWidth(),
                            contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp),
                            verticalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            val others = devices.filter { (viewModel.otherUnread[it.id] ?: 0) > 0 }
                            if (others.isNotEmpty() && searchQuery.isBlank()) {
                                item(key = "other_unread_hdr") {
                                    SectionTitle("workspace.other_unread", others.sumOf { viewModel.otherUnread[it.id] ?: 0 })
                                }
                                listItems(others, key = { "offline:${it.id}" }) { device ->
                                    TextButton(onClick = { switchHostId = device.id }) {
                                        Text("${device.displayAlias} · ${viewModel.otherUnread[device.id]}")
                                    }
                                }
                            }
                            val alerts = filteredPins.flatMap { pin ->
                                val rule = rules[pin.id]
                                val pending = rule?.live?.bot?.pending.orEmpty()
                                val pendingIds = pending.map { it.id }.toSet()
                                val entries = pending + rule?.timelineItems.orEmpty().filter { it.unread == true && it.id !in pendingIds }
                                if (entries.isEmpty() && pin.unreadAlertCount > 0) listOf(pin to null) else entries.map { pin to it }
                            }.sortedByDescending { it.second?.timestampMs ?: 0L }
                            if (alerts.isNotEmpty()) {
                                val groupedAlerts = groupUnreadAlerts(alerts)
                                item(key = "alerts_hdr") {
                                    Row(
                                        Modifier.fillMaxWidth(),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.SpaceBetween
                                    ) {
                                        SectionTitle("detail.alerts", alerts.size)
                                        if (allowControl && followStatuses != null) {
                                            TextButton(onClick = {
                                                alerts.groupBy { it.first.id }.forEach { (pinId, rows) ->
                                                    val entryIds = rows.mapNotNull { it.second?.id }
                                                    if (entryIds.isNotEmpty()) {
                                                        viewModel.markVisibleRead(pinId, rules[pinId]?.live?.bot?.id, entryIds)
                                                    } else {
                                                        viewModel.markPinAllRead(pinId)
                                                    }
                                                }
                                            }) { Text(tr("workspace.read_all"), color = colors.azure) }
                                        }
                                    }
                                }
                                listItems(groupedAlerts, key = { "alert_group:${it.id}" }) { group ->
                                    val app = apps.firstOrNull { it.bundleId.equals(group.primaryPin.bundleID, true) }
                                    GroupedAlertCard(
                                        group = group,
                                        appIconBase64 = app?.iconPngB64,
                                        canMarkRead = allowControl && followStatuses != null,
                                        colors = colors,
                                        onDetail = { viewModel.openPinDetail(group.primaryPin.id, entryId = group.latestEntry?.id) },
                                        onRemote = {
                                            if (allowControl && followStatuses != null) {
                                                group.rows.groupBy { it.first.id }.forEach { (pinId, rows) ->
                                                    val entryIds = rows.mapNotNull { it.second?.id }
                                                    if (entryIds.isNotEmpty()) {
                                                        viewModel.markVisibleRead(pinId, rules[pinId]?.live?.bot?.id, entryIds)
                                                    } else {
                                                        viewModel.markPinAllRead(pinId)
                                                    }
                                                }
                                            }
                                            viewModel.openWatchedPinRemote(group.primaryPin, group.latestEntry?.id)
                                        },
                                        onMarkRead = {
                                            group.rows.groupBy { it.first.id }.forEach { (pinId, rows) ->
                                                val entryIds = rows.mapNotNull { it.second?.id }
                                                if (entryIds.isNotEmpty()) {
                                                    viewModel.markVisibleRead(pinId, rules[pinId]?.live?.bot?.id, entryIds)
                                                } else {
                                                    viewModel.markPinAllRead(pinId)
                                                }
                                            }
                                        }
                                    )
                                }
                            }
                            if (localTasks.isEmpty() && watchedStreamPins.isEmpty()) {
                                item(key = "empty_watch") {
                                    EmptyWatchCard(
                                        isSearching = searchQuery.isNotBlank(),
                                        colors = colors,
                                        onGoToApps = { activeTab = WorkbenchBottomTab.APPS }
                                    )
                                }
                            } else {
                                item(key = "following_hdr") {
                                    SectionTitle("workspace.following", localTasks.size + watchedStreamPins.size)
                                }
                                listItems(localTasks, key = { "status:${it.id}" }) { task ->
                                    val app = apps.firstOrNull { it.bundleId.equals(task.bundleID, true) }
                                    Surface(
                                        shape = RoundedCornerShape(14.dp),
                                        color = colors.surface,
                                        border = BorderStroke(0.8.dp, colors.border)
                                    ) {
                                        Row(
                                            Modifier.fillMaxWidth().padding(12.dp),
                                            verticalAlignment = Alignment.CenterVertically,
                                            horizontalArrangement = Arrangement.spacedBy(10.dp)
                                        ) {
                                            Base64AppIcon(app?.iconPngB64.orEmpty(), task.appName, 34.dp)
                                            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                                                Text(
                                                    listOf(task.appName, task.template).filter { it.isNotBlank() }.joinToString(" · "),
                                                    color = colors.ink,
                                                    fontSize = 14.5.sp,
                                                    fontWeight = FontWeight.SemiBold,
                                                    maxLines = 2,
                                                    overflow = TextOverflow.Ellipsis
                                                )
                                                Text(tr("workspace.status_only"), color = colors.muted, fontSize = 12.sp)
                                            }
                                            Surface(
                                                color = if (task.paused) colors.recessed else colors.emeraldSoft,
                                                shape = RoundedCornerShape(999.dp)
                                            ) {
                                                Text(
                                                    tr(if (task.paused) "activity.paused" else "activity.running"),
                                                    color = if (task.paused) colors.muted else colors.emerald,
                                                    fontSize = 11.5.sp,
                                                    fontWeight = FontWeight.Medium,
                                                    modifier = Modifier.padding(horizontal = 9.dp, vertical = 4.dp)
                                                )
                                            }
                                        }
                                    }
                                }
                                listItems(watchedStreamPins, key = { it.id }) { pin ->
                                    val app = apps.firstOrNull { it.bundleId.equals(pin.bundleID, true) }
                                    WatchedTaskStreamCard(
                                        pin = pin,
                                        thumbnail = pinThumbnails[pin.id],
                                        appIconBase64 = app?.iconPngB64,
                                        rule = rules[pin.id],
                                        colors = colors,
                                        onDetail = { viewModel.openPinDetail(pin.id) },
                                        onRemote = { viewModel.openWatchedPinRemote(pin) }
                                    )
                                }
                            }
                            item(key = "bottom_spacer") {
                                Spacer(Modifier.height(10.dp))
                            }
                        }
                    }
                }
                WorkbenchBottomTab.APPS -> {
                    Column(modifier = Modifier.fillMaxSize()) {
                        WorkbenchHostTopBar(
                            hostName = hostName,
                            linkLabel = linkLabel,
                            linkMode = linkQuality.linkMode,
                            allowControl = allowControl,
                            privacyCurtainEnabled = privacyCurtainEnabled,
                            showAddWindow = true,
                            colors = colors,
                            onBack = { showDisconnectConfirm = true },
                            onAddWindow = {
                                showNewPinSheet = true
                                viewModel.requestCandidateWindows()
                            }
                        )
                        if (hostScreenLocked) {
                            HostLockedBanner(colors = colors, onWake = { viewModel.wakeHostDisplay() })
                        }
                        HostSearchRefreshRow(
                            query = appsSearchQuery,
                            placeholder = tr("home.search_host_windows"),
                            colors = colors,
                            onQueryChange = { appsSearchQuery = it },
                            onRefresh = { viewModel.requestDingPinSnapshot(); viewModel.requestHostAppLibrary() }
                        )
                        LazyColumn(
                            modifier = Modifier.weight(1f).fillMaxWidth(),
                            contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            if (allComputerApps.isEmpty()) {
                                item(key = "empty_apps") {
                                    EmptyPinsCard(isSearching = appsSearchQuery.isNotBlank(), colors = colors)
                                }
                            } else {
                                for (installed in listOf(false, true)) {
                                    val section = allComputerApps.filter { it.isInstalledOnly == installed }
                                    if (section.isEmpty()) continue
                                    item(key = "hdr:${if (installed) "installed" else "running"}") {
                                        val text = tr(if (installed) "workspace.installed" else "workspace.running")
                                        if (installed) {
                                            TextButton(onClick = { showInstalled = !showInstalled }) {
                                                Text(text + if (showInstalled) "  ▴" else "  ▾", color = colors.ink)
                                            }
                                        } else {
                                            Text(text, color = colors.muted, fontSize = 13.sp, fontWeight = FontWeight.Medium, modifier = Modifier.padding(horizontal = 4.dp))
                                        }
                                    }
                                    if (installed && !showInstalled) continue
                                    item(key = "group:${if (installed) "installed" else "running"}") {
                                        Surface(
                                            color = colors.surface,
                                            shape = RoundedCornerShape(14.dp),
                                            border = BorderStroke(0.8.dp, colors.border),
                                            modifier = Modifier.fillMaxWidth()
                                        ) {
                                            Column(Modifier.fillMaxWidth()) {
                                                section.forEachIndexed { idx, app ->
                                                    if (idx > 0) {
                                                        HorizontalDivider(
                                                            color = colors.border,
                                                            thickness = 0.6.dp,
                                                            modifier = Modifier.padding(start = 58.dp)
                                                        )
                                                    }
                                                    val isWatched = app.bundleId.lowercase() in watchedBundles
                                                    Row(
                                                        Modifier
                                                            .fillMaxWidth()
                                                            .clickable { viewModel.openHostApp(app) }
                                                            .heightIn(min = 58.dp)
                                                            .padding(horizontal = 12.dp, vertical = 8.dp),
                                                        verticalAlignment = Alignment.CenterVertically,
                                                        horizontalArrangement = Arrangement.spacedBy(12.dp)
                                                    ) {
                                                        Base64AppIcon(app.iconPngB64, app.name, 34.dp)
                                                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                                                Text(
                                                                    app.name,
                                                                    color = colors.ink,
                                                                    fontSize = 15.sp,
                                                                    fontWeight = FontWeight.Medium,
                                                                    maxLines = 1,
                                                                    overflow = TextOverflow.Ellipsis,
                                                                    modifier = Modifier.weight(1f, fill = false)
                                                                )
                                                                if (isWatched) {
                                                                    Box(Modifier.size(6.dp).background(colors.emerald, CircleShape))
                                                                }
                                                                if (app.windowCount > 1) {
                                                                    Text(
                                                                        app.windowCount.toString(),
                                                                        color = colors.muted,
                                                                        fontSize = 11.sp,
                                                                        fontWeight = FontWeight.Medium,
                                                                        modifier = Modifier
                                                                            .background(colors.recessed, RoundedCornerShape(999.dp))
                                                                            .padding(horizontal = 6.dp, vertical = 1.dp)
                                                                    )
                                                                }
                                                            }
                                                            val id = viewModel.preferredWindow(app)
                                                            app.windows.firstOrNull { it.windowId == id && it.title.isNotBlank() }?.let {
                                                                Text(it.title, color = colors.muted, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                                            }
                                                        }
                                                        Box(
                                                            Modifier
                                                                .size(34.dp)
                                                                .clip(CircleShape)
                                                                .background(colors.recessed),
                                                            contentAlignment = Alignment.Center
                                                        ) {
                                                            Icon(Icons.Rounded.DesktopMac, tr("wb.card_remote"), tint = colors.muted, modifier = Modifier.size(16.dp))
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                            item(key = "apps_bottom_spacer") {
                                Spacer(Modifier.height(10.dp))
                            }
                        }
                    }
                }
                WorkbenchBottomTab.DEVICE -> {
                // Tab 2: Device ("设备")
                Column(
                    modifier = Modifier
                        .fillMaxSize()
                        .verticalScroll(rememberScrollState())
                        .padding(bottom = 22.dp),
                    verticalArrangement = Arrangement.spacedBy(14.dp)
                ) {
                    WorkbenchTitle(tr("wb.tab_devices"), colors)

                    // Connected Host Card
                    Surface(
                        color = colors.surface,
                        shape = RoundedCornerShape(10.dp),
                        border = BorderStroke(1.dp, colors.border),
                        modifier = Modifier.fillMaxWidth().padding(horizontal = 22.dp)
                    ) {
                        Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(12.dp)
                            ) {
                                PrismBrandMark(size = 36.dp)
                                Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                    Text(hostName.ifBlank { tr("device.default_mac") }, color = colors.ink, fontSize = 16.sp, fontWeight = FontWeight.Medium)
                                    Text(linkLabel, color = colors.muted, fontFamily = FontFamily.Monospace, fontSize = 11.5.sp)
                                }
                                Surface(color = colors.emeraldSoft, shape = RoundedCornerShape(3.dp)) {
                                    Text(
                                        text = tr("common.connected"),
                                        color = colors.emerald,
                                        fontSize = 11.sp,
                                        fontWeight = FontWeight.Medium,
                                        modifier = Modifier.padding(horizontal = 9.dp, vertical = 4.dp)
                                    )
                                }
                            }
                            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                Button(
                                    onClick = { viewModel.wakeHostDisplay() },
                                    colors = ButtonDefaults.buttonColors(containerColor = colors.azureSoft, contentColor = colors.azure),
                                    shape = RoundedCornerShape(11.dp),
                                    modifier = Modifier.weight(1f).heightIn(min = 44.dp)
                                ) {
                                    Icon(Icons.Rounded.Bolt, contentDescription = null, modifier = Modifier.size(16.dp))
                                    Spacer(Modifier.width(5.dp))
                                    Text(tr("home.wake_host"), fontSize = 12.5.sp, fontWeight = FontWeight.Medium, maxLines = 1)
                                }
                                Button(
                                    onClick = { viewModel.openFullDesktopFallback() },
                                    colors = ButtonDefaults.buttonColors(containerColor = colors.recessed, contentColor = colors.ink),
                                    shape = RoundedCornerShape(11.dp),
                                    modifier = Modifier.weight(1f).heightIn(min = 44.dp)
                                ) {
                                    Icon(Icons.Rounded.DesktopMac, contentDescription = null, modifier = Modifier.size(16.dp))
                                    Spacer(Modifier.width(5.dp))
                                    Text(tr("device.full_desktop"), fontSize = 12.5.sp, fontWeight = FontWeight.Medium, maxLines = 1)
                                }
                            }
                        }
                    }

                    // Computer Controls
                    Surface(
                        color = colors.surface,
                        shape = RoundedCornerShape(10.dp),
                        border = BorderStroke(1.dp, colors.border),
                        modifier = Modifier.fillMaxWidth().padding(horizontal = 22.dp)
                    ) {
                        Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                            Text(tr("wb.section_device_status"), color = colors.muted, fontSize = 12.sp, fontWeight = FontWeight.Medium)

                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.SpaceBetween
                            ) {
                                Column(modifier = Modifier.weight(1f).padding(end = 12.dp)) {
                                    Text(tr("home.keep_awake_title"), color = colors.ink, fontSize = 14.sp, fontWeight = FontWeight.Medium)
                                    Text(tr("home.keep_awake_sub"), color = colors.muted, fontSize = 12.sp)
                                }
                                Switch(
                                    checked = keepAwakeActive,
                                    onCheckedChange = { viewModel.toggleHostKeepAwake(it) },
                                    colors = SwitchDefaults.colors(checkedTrackColor = colors.azure)
                                )
                            }

                            HorizontalDivider(color = colors.border, thickness = 0.75.dp)

                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.SpaceBetween
                            ) {
                                Column(modifier = Modifier.weight(1f).padding(end = 12.dp)) {
                                    Text(tr("home.privacy_title"), color = colors.ink, fontSize = 14.sp, fontWeight = FontWeight.Medium)
                                    Text(tr("home.privacy_sub"), color = colors.muted, fontSize = 12.sp)
                                }
                                Switch(
                                    checked = privacyCurtainEnabled,
                                    onCheckedChange = { viewModel.togglePrivacyCurtain(it, privacyLockOnExit) },
                                    colors = SwitchDefaults.colors(checkedTrackColor = colors.emerald)
                                )
                            }

                            if (privacyCurtainEnabled) {
                                HorizontalDivider(color = colors.border, thickness = 0.75.dp)
                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.SpaceBetween
                                ) {
                                    Text(
                                        text = tr("wb.host_lock_on_exit"),
                                        color = colors.ink,
                                        fontSize = 13.5.sp,
                                        fontWeight = FontWeight.Medium,
                                        modifier = Modifier.weight(1f).padding(end = 12.dp)
                                    )
                                    Switch(
                                        checked = privacyLockOnExit,
                                        onCheckedChange = { viewModel.togglePrivacyCurtain(true, it) },
                                        colors = SwitchDefaults.colors(checkedTrackColor = colors.emerald)
                                    )
                                }
                            }
                        }
                    }

                    // Disconnect
                    Surface(
                        onClick = { showDisconnectConfirm = true },
                        color = colors.vermilionSoft,
                        shape = RoundedCornerShape(14.dp),
                        border = BorderStroke(1.dp, colors.vermilion.copy(alpha = 0.35f)),
                        modifier = Modifier.fillMaxWidth().padding(horizontal = 22.dp).heightIn(min = 48.dp)
                    ) {
                        Row(
                            modifier = Modifier.padding(vertical = 13.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.Center
                        ) {
                            Icon(Icons.Rounded.PowerSettingsNew, contentDescription = null, tint = colors.vermilion, modifier = Modifier.size(17.dp))
                            Spacer(Modifier.width(7.dp))
                            Text(tr("lobby.back_to_devices"), color = colors.vermilion, fontSize = 14.sp, fontWeight = FontWeight.Medium)
                        }
                    }
                }
                }
                WorkbenchBottomTab.SETTINGS -> {
                    // Tab 4: Settings ("设置")
                    MobileSettingsScreen(
                        viewModel = viewModel,
                        isConnected = true
                    )
                }
            }
        }

        // Bottom 4-Tab Navigation Bar: Watch / Apps / Device / Settings
        DingPinBottomNavBar(
            items = listOf(
                DingPinNavTabItem(
                    label = tr("workspace.focus"),
                    icon = if (activeTab == WorkbenchBottomTab.WATCH) Icons.Rounded.Visibility else Icons.Rounded.NotificationsNone,
                    selected = activeTab == WorkbenchBottomTab.WATCH,
                    showBadgeDot = hasUnreadAlert,
                    onClick = { activeTab = WorkbenchBottomTab.WATCH }
                ),
                DingPinNavTabItem(
                    label = tr("wb.tab_pins"),
                    icon = Icons.Rounded.GridView,
                    selected = activeTab == WorkbenchBottomTab.APPS,
                    onClick = { activeTab = WorkbenchBottomTab.APPS }
                ),
                DingPinNavTabItem(
                    label = tr("wb.tab_devices"),
                    icon = Icons.Rounded.DesktopMac,
                    selected = activeTab == WorkbenchBottomTab.DEVICE,
                    onClick = { activeTab = WorkbenchBottomTab.DEVICE }
                ),
                DingPinNavTabItem(
                    label = tr("wb.tab_settings"),
                    icon = Icons.Rounded.Settings,
                    selected = activeTab == WorkbenchBottomTab.SETTINGS,
                    onClick = { activeTab = WorkbenchBottomTab.SETTINGS }
                )
            ),
            colors = colors
        )
    }

    }

    // New Pin Candidate Window Sheet
    if (showNewPinSheet) {
        val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
        var pickerQuery by rememberSaveable { mutableStateOf("") }
        val filteredCandidates = remember(candidateWindows, pickerQuery) {
            val pq = pickerQuery.trim().lowercase()
            candidateWindows.groupBy { it.bundleId.lowercase().ifBlank { "#${it.windowId}" } }.values
                .filter { group -> group.any { it.appName.contains(pq, true) || it.title.contains(pq, true) || it.bundleId.contains(pq, true) } }
                .map { group -> (group.firstOrNull { it.alreadyPinned } ?: group.first()) to group.size }
        }

        ModalBottomSheet(
            onDismissRequest = { showNewPinSheet = false },
            sheetState = sheetState,
            containerColor = colors.surface,
            contentColor = colors.ink
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .navigationBarsPadding()
                    .padding(horizontal = 16.dp)
                    .padding(bottom = 26.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Column(modifier = Modifier.weight(1f)) {
                        Text(tr("home.new_pin_sheet_title"), color = colors.ink, fontSize = 17.sp, fontWeight = FontWeight.Medium)
                        Text(tr("home.new_pin_sheet_sub"), color = colors.muted, fontSize = 12.sp)
                    }
                    IconButton(onClick = { viewModel.requestCandidateWindows() }, modifier = Modifier.size(40.dp)) {
                        Icon(Icons.Rounded.Refresh, contentDescription = tr("btn.refresh"), tint = colors.azure)
                    }
                }

                OutlinedTextField(
                    value = pickerQuery,
                    onValueChange = { pickerQuery = it },
                    placeholder = { Text(tr("home.search_host_windows"), color = colors.muted, fontSize = 13.sp) },
                    leadingIcon = { Icon(Icons.Rounded.Search, contentDescription = null, tint = colors.azure, modifier = Modifier.size(18.dp)) },
                    singleLine = true,
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier.fillMaxWidth(),
                    colors = OutlinedTextFieldDefaults.colors(
                        focusedContainerColor = colors.recessed,
                        unfocusedContainerColor = colors.recessed,
                        focusedTextColor = colors.ink,
                        unfocusedTextColor = colors.ink,
                        focusedBorderColor = colors.azure,
                        unfocusedBorderColor = colors.border
                    )
                )

                if (isLoadingCandidates && candidateWindows.isEmpty()) {
                    Box(modifier = Modifier.fillMaxWidth().padding(vertical = 32.dp), contentAlignment = Alignment.Center) {
                        CircularProgressIndicator(modifier = Modifier.size(26.dp), color = colors.azure, strokeWidth = 2.5.dp)
                    }
                } else if (filteredCandidates.isEmpty()) {
                    Box(modifier = Modifier.fillMaxWidth().padding(vertical = 26.dp), contentAlignment = Alignment.Center) {
                        Text(tr("home.no_host_windows"), color = colors.muted, fontSize = 13.sp)
                    }
                } else {
                    LazyVerticalGrid(
                        columns = GridCells.Adaptive(96.dp),
                        modifier = Modifier.fillMaxWidth().height(340.dp),
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        verticalArrangement = Arrangement.spacedBy(12.dp)
                    ) {
                        items(filteredCandidates, key = { it.first.windowId }) { (cand, count) ->
                            val app = apps.firstOrNull { it.bundleId.equals(cand.bundleId, true) }
                            CandidateAppTile(cand, count, app?.iconPngB64, enabled = allowControl || cand.alreadyPinned) {
                                showNewPinSheet = false
                                val pin = watchedPins.firstOrNull { it.windowId == cand.windowId }
                                if (pin != null) viewModel.openPinDetail(pin.id)
                                else viewModel.createSingleWindowPin(cand.windowId)
                            }
                        }
                    }
                }
            }
        }
    }

    if (showDisconnectConfirm) {
        AlertDialog(
            onDismissRequest = { showDisconnectConfirm = false },
            containerColor = colors.surface,
            titleContentColor = colors.ink,
            textContentColor = colors.muted,
            title = { Text(tr("home.disconnect_confirm_title"), fontWeight = FontWeight.Medium) },
            text = { Text(tr("home.disconnect_confirm_msg")) },
            confirmButton = {
                TextButton(
                    onClick = {
                        showDisconnectConfirm = false
                        viewModel.disconnect()
                    }
                ) {
                    Text(tr("btn.disconnect"), color = colors.vermilion, fontWeight = FontWeight.Medium)
                }
            },
            dismissButton = {
                TextButton(onClick = { showDisconnectConfirm = false }) {
                    Text(tr("btn.cancel"), color = colors.ink)
                }
            }
        )
    }
}

@Composable
private fun WorkbenchHostTopBar(
    hostName: String,
    linkLabel: String,
    linkMode: String,
    allowControl: Boolean,
    privacyCurtainEnabled: Boolean,
    showAddWindow: Boolean,
    colors: DingPinColors,
    onBack: () -> Unit,
    onAddWindow: () -> Unit
) {
    val isRelay = linkMode.lowercase() in setOf("wan_relay", "relay")
    val statusDotColor = if (isRelay || !allowControl) colors.amber else colors.emerald
    Column(Modifier.fillMaxWidth().background(colors.canvas)) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = 6.dp, end = 14.dp, top = 6.dp, bottom = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            IconButton(onClick = onBack) {
                Icon(Icons.AutoMirrored.Rounded.ArrowBack, tr("lobby.back_to_devices"), tint = colors.ink)
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    hostName.ifBlank { tr("device.default_mac") },
                    color = colors.ink,
                    fontSize = 17.sp,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    Box(Modifier.size(7.dp).background(statusDotColor, CircleShape))
                    Text(
                        linkLabel,
                        fontSize = 12.sp,
                        color = colors.muted,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                    if (privacyCurtainEnabled) {
                        Text(
                            tr("home.privacy_on_badge"),
                            fontSize = 10.5.sp,
                            fontWeight = FontWeight.Medium,
                            color = colors.azure,
                            modifier = Modifier
                                .background(colors.azureSoft, RoundedCornerShape(999.dp))
                                .padding(horizontal = 6.dp, vertical = 1.dp)
                        )
                    }
                }
            }
            if (showAddWindow) {
                Surface(
                    onClick = onAddWindow,
                    color = colors.azureSoft,
                    contentColor = colors.azure,
                    shape = CircleShape,
                    modifier = Modifier.size(38.dp)
                ) {
                    Box(contentAlignment = Alignment.Center) {
                        Icon(Icons.Rounded.Add, contentDescription = tr("home.new_pin_btn"), modifier = Modifier.size(20.dp))
                    }
                }
            }
        }
        HorizontalDivider(color = colors.border, thickness = 0.6.dp)
    }
}

@Composable
private fun HostLockedBanner(colors: DingPinColors, onWake: () -> Unit) {
    Surface(
        color = colors.amberSoft,
        shape = RoundedCornerShape(12.dp),
        border = BorderStroke(1.dp, colors.amber.copy(alpha = 0.4f)),
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 14.dp, vertical = 4.dp)
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 9.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Text(
                text = tr("home.locked_banner"),
                color = colors.amber,
                fontSize = 11.5.sp,
                lineHeight = 16.sp,
                fontWeight = FontWeight.Medium,
                modifier = Modifier.weight(1f)
            )
            Surface(
                onClick = onWake,
                color = colors.amber.copy(alpha = 0.16f),
                shape = RoundedCornerShape(8.dp),
                border = BorderStroke(1.dp, colors.amber.copy(alpha = 0.45f))
            ) {
                Text(
                    text = tr("home.wake_short"),
                    color = colors.amber,
                    fontSize = 11.5.sp,
                    fontWeight = FontWeight.Medium,
                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 5.dp)
                )
            }
        }
    }
}

@Composable
private fun HostSearchRefreshRow(
    query: String,
    placeholder: String,
    colors: DingPinColors,
    onQueryChange: (String) -> Unit,
    onRefresh: () -> Unit
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 12.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        OutlinedTextField(
            value = query,
            onValueChange = onQueryChange,
            placeholder = { Text(placeholder, color = colors.muted, fontSize = 13.5.sp, maxLines = 1, overflow = TextOverflow.Ellipsis) },
            leadingIcon = { Icon(Icons.Rounded.Search, contentDescription = null, tint = colors.muted, modifier = Modifier.size(18.dp)) },
            trailingIcon = {
                if (query.isNotEmpty()) {
                    IconButton(onClick = { onQueryChange("") }) {
                        Icon(Icons.Rounded.Close, contentDescription = tr("btn.clear"), tint = colors.muted, modifier = Modifier.size(16.dp))
                    }
                }
            },
            singleLine = true,
            shape = RoundedCornerShape(14.dp),
            modifier = Modifier.weight(1f),
            colors = OutlinedTextFieldDefaults.colors(
                focusedContainerColor = colors.surface,
                unfocusedContainerColor = colors.surface,
                focusedTextColor = colors.ink,
                unfocusedTextColor = colors.ink,
                focusedBorderColor = colors.azure,
                unfocusedBorderColor = colors.border
            )
        )
        Surface(
            onClick = onRefresh,
            color = colors.surface,
            shape = RoundedCornerShape(14.dp),
            border = BorderStroke(1.dp, colors.border),
            modifier = Modifier.size(48.dp)
        ) {
            Box(contentAlignment = Alignment.Center) {
                Icon(
                    imageVector = Icons.Rounded.Refresh,
                    contentDescription = tr("btn.refresh"),
                    tint = colors.muted,
                    modifier = Modifier.size(20.dp)
                )
            }
        }
    }
}

@Composable
private fun EmptyWatchCard(isSearching: Boolean, colors: DingPinColors, onGoToApps: () -> Unit) {
    Surface(
        color = colors.surface,
        shape = RoundedCornerShape(16.dp),
        border = BorderStroke(1.dp, colors.border),
        modifier = Modifier.fillMaxWidth().padding(top = 8.dp)
    ) {
        Column(
            modifier = Modifier.padding(horizontal = 18.dp, vertical = 32.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Icon(
                imageVector = if (isSearching) Icons.Rounded.Search else Icons.Rounded.VisibilityOff,
                contentDescription = null,
                tint = colors.muted,
                modifier = Modifier.size(30.dp)
            )
            Text(
                text = if (!isSearching) tr("home.empty_watch_title") else tr("home.empty_search"),
                color = colors.ink,
                fontSize = 15.sp,
                fontWeight = FontWeight.SemiBold
            )
            if (!isSearching) {
                Text(
                    text = tr("home.empty_watch_sub"),
                    color = colors.muted,
                    fontSize = 12.5.sp,
                    lineHeight = 18.sp
                )
                Spacer(Modifier.height(4.dp))
                Surface(
                    onClick = onGoToApps,
                    color = colors.azureSoft,
                    contentColor = colors.azure,
                    shape = RoundedCornerShape(999.dp)
                ) {
                    Text(
                        text = tr("wb.tab_pins"),
                        fontSize = 12.5.sp,
                        fontWeight = FontWeight.SemiBold,
                        modifier = Modifier.padding(horizontal = 14.dp, vertical = 7.dp)
                    )
                }
            }
        }
    }
}

@Composable
private fun EmptyPinsCard(isSearching: Boolean, colors: DingPinColors) {
    Surface(
        color = colors.surface,
        shape = RoundedCornerShape(10.dp),
        border = BorderStroke(1.dp, colors.border),
        modifier = Modifier.fillMaxWidth()
    ) {
        Column(
            modifier = Modifier.padding(horizontal = 18.dp, vertical = 28.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Text(
                text = if (!isSearching) tr("home.empty_pins_title") else tr("home.empty_search"),
                color = colors.ink,
                fontSize = 15.sp,
                fontWeight = FontWeight.Medium
            )
            if (!isSearching) {
                Text(
                    text = tr("home.empty_pins_sub"),
                    color = colors.muted,
                    fontSize = 12.sp,
                    lineHeight = 18.sp
                )
            }
        }
    }
}

@Composable
internal fun WorkbenchTitle(title: String, colors: DingPinColors) {
    Column(Modifier.fillMaxWidth().background(colors.canvas)) {
        Box(
            Modifier
                .fillMaxWidth()
                .heightIn(min = 54.dp)
                .padding(horizontal = 20.dp, vertical = 10.dp),
            contentAlignment = Alignment.CenterStart
        ) {
            Text(title, color = colors.ink, fontSize = 22.sp, fontWeight = FontWeight.SemiBold)
        }
        HorizontalDivider(color = colors.border, thickness = 0.6.dp)
    }
}

@Composable
private fun SectionTitle(key: String, count: Int) {
    Text("${tr(key)}  $count", color = LocalDingPinColors.current.muted, fontSize = 13.sp, fontWeight = FontWeight.Medium)
}

private data class GroupedAlertItem(
    val id: String,
    val primaryPin: CompanionPinSummary,
    val rows: List<Pair<CompanionPinSummary, ren.onekb.openuu.DingPinWatchTimelineItem?>>,
    val latestEntry: ren.onekb.openuu.DingPinWatchTimelineItem?,
    val count: Int,
    val latestSummary: String,
    val secondaryLines: List<String>,
    val hiddenCount: Int,
    val highestSeverity: String
)

private fun normalizeAlertSnippet(raw: String): String {
    var text = raw.trim()
    while (text.endsWith("|") || text.endsWith("｜")) {
        text = text.dropLast(1).trim()
    }
    return text
}

private fun alertRowSummary(row: Pair<CompanionPinSummary, ren.onekb.openuu.DingPinWatchTimelineItem?>): String {
    val (pin, entry) = row
    val raw = listOfNotNull(
        entry?.summary,
        entry?.headline,
        pin.alertSummary,
        pin.alertHeadline,
        pin.stateLabel
    ).map { it.trim() }.firstOrNull { it.isNotEmpty() }.orEmpty()
    return stripMarkdownForPreview(raw)
}

private fun groupUnreadAlerts(
    rows: List<Pair<CompanionPinSummary, ren.onekb.openuu.DingPinWatchTimelineItem?>>
): List<GroupedAlertItem> {
    val buckets = LinkedHashMap<String, MutableList<Pair<CompanionPinSummary, ren.onekb.openuu.DingPinWatchTimelineItem?>>>()
    for (row in rows) {
        val bundle = row.first.bundleID.trim().lowercase()
        val key = bundle.ifEmpty { row.first.id }
        buckets.getOrPut(key) { mutableListOf() }.add(row)
    }
    return buckets.entries.mapNotNull { (key, items) ->
        val first = items.firstOrNull() ?: return@mapNotNull null
        val count = if (items.any { it.second != null }) items.size else maxOf(1, first.first.unreadAlertCount)
        val latestRaw = alertRowSummary(first)
        val latestNorm = normalizeAlertSnippet(latestRaw)
        val seenNorms = HashSet<String>().apply { if (latestNorm.isNotEmpty()) add(latestNorm) }
        val secondary = ArrayList<String>(2)
        for (item in items.drop(1)) {
            if (secondary.size >= 2) break
            val text = alertRowSummary(item)
            val norm = normalizeAlertSnippet(text)
            if (norm.isEmpty()) continue
            if (latestNorm.isNotEmpty() && latestNorm.startsWith(norm)) continue
            if (!seenNorms.add(norm)) continue
            secondary.add(text)
        }
        val hidden = maxOf(0, count - 1 - secondary.size)
        val severities = items.map { (it.second?.severity ?: first.first.alertSeverity ?: "info").lowercase() }
        val highest = when {
            "critical" in severities -> "critical"
            "warning" in severities -> "warning"
            else -> "info"
        }
        GroupedAlertItem(
            id = key,
            primaryPin = first.first,
            rows = items,
            latestEntry = first.second,
            count = count,
            latestSummary = latestRaw,
            secondaryLines = secondary,
            hiddenCount = hidden,
            highestSeverity = highest
        )
    }
}

@Composable
private fun GroupedAlertCard(
    group: GroupedAlertItem,
    appIconBase64: String?,
    canMarkRead: Boolean,
    colors: DingPinColors,
    onDetail: () -> Unit,
    onRemote: () -> Unit,
    onMarkRead: () -> Unit
) {
    val pin = group.primaryPin
    val appTitle = pin.appName.ifBlank { pin.title }
    val winTitle = pin.title.trim()
    val meta = listOf(
        if (winTitle != appTitle) winTitle else "",
        group.latestEntry?.timeText.orEmpty()
    ).filter { it.isNotBlank() }.joinToString(" · ")
    val isUrgent = group.highestSeverity == "critical" || group.highestSeverity == "warning"
    val badgeFg = if (isUrgent) colors.amber else colors.azure
    val badgeBg = if (isUrgent) colors.amberSoft else colors.azureSoft

    Surface(
        color = colors.surface,
        shape = RoundedCornerShape(14.dp),
        border = BorderStroke(1.dp, if (isUrgent) colors.amber.copy(alpha = 0.35f) else colors.azure.copy(alpha = 0.28f)),
        shadowElevation = if (colors.isDark) 0.dp else 1.5.dp,
        modifier = Modifier.fillMaxWidth()
    ) {
        Column(
            modifier = Modifier.fillMaxWidth().padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Base64AppIcon(
                    base64 = pin.iconBase64?.takeIf { it.isNotBlank() } ?: appIconBase64,
                    fallbackName = appTitle,
                    size = 28.dp
                )
                Column(
                    modifier = Modifier.weight(1f),
                    verticalArrangement = Arrangement.spacedBy(2.dp)
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        Text(
                            text = appTitle,
                            color = colors.ink,
                            fontSize = 14.5.sp,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f, fill = false)
                        )
                        if (group.count > 1) {
                            Surface(color = badgeBg, shape = RoundedCornerShape(999.dp)) {
                                Text(
                                    text = tr("home.unread_count_badge", group.count),
                                    color = badgeFg,
                                    fontSize = 11.sp,
                                    fontWeight = FontWeight.SemiBold,
                                    modifier = Modifier.padding(horizontal = 7.dp, vertical = 2.dp)
                                )
                            }
                        }
                    }
                    if (meta.isNotEmpty()) {
                        Text(
                            text = meta,
                            color = colors.muted,
                            fontSize = 11.5.sp,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                }
                Surface(
                    onClick = onRemote,
                    color = colors.azureSoft,
                    contentColor = colors.azure,
                    shape = RoundedCornerShape(999.dp)
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(4.dp)
                    ) {
                        Icon(Icons.Rounded.DesktopMac, contentDescription = null, modifier = Modifier.size(13.dp))
                        Text(
                            text = tr("detail.handle_action"),
                            fontSize = 12.sp,
                            fontWeight = FontWeight.SemiBold
                        )
                    }
                }
            }

            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(8.dp))
                    .clickable(onClick = onDetail),
                verticalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                if (group.latestSummary.isNotEmpty()) {
                    Text(
                        text = group.latestSummary,
                        color = colors.ink,
                        fontSize = 14.5.sp,
                        lineHeight = 20.sp,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis
                    )
                }
                if (group.secondaryLines.isNotEmpty()) {
                    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        group.secondaryLines.forEach { line ->
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp)
                            ) {
                                Box(
                                    modifier = Modifier
                                        .width(2.dp)
                                        .height(12.dp)
                                        .background(colors.borderStrong, RoundedCornerShape(1.dp))
                                )
                                Text(
                                    text = line,
                                    color = colors.muted,
                                    fontSize = 12.sp,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                        }
                    }
                }
                if (group.hiddenCount > 0) {
                    Text(
                        text = tr("home.more_alerts_hint", group.hiddenCount),
                        color = colors.muted,
                        fontSize = 11.sp
                    )
                }
            }

            HorizontalDivider(color = colors.border.copy(alpha = 0.8f), thickness = 0.6.dp)

            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Text(
                    text = if (group.count > 1) tr("home.view_all_alerts", group.count) else tr("workspace.evidence"),
                    color = colors.azure,
                    fontSize = 12.5.sp,
                    fontWeight = FontWeight.Medium,
                    modifier = Modifier
                        .clickable(onClick = onDetail)
                        .padding(vertical = 4.dp)
                )
                if (canMarkRead) {
                    Text(
                        text = tr("detail.mark_read"),
                        color = colors.muted,
                        fontSize = 12.5.sp,
                        fontWeight = FontWeight.Medium,
                        modifier = Modifier
                            .clickable(onClick = onMarkRead)
                            .padding(vertical = 4.dp)
                    )
                }
            }
        }
    }
}

@Composable
private fun TaskRow(pin: CompanionPinSummary, alert: Boolean, status: String, time: String, activity: String?, onDetail: () -> Unit,
                    onRemote: () -> Unit) {
    val colors = LocalDingPinColors.current
    val title = listOf(pin.appName, pin.title, time).distinct().filter { it.isNotBlank() }.joinToString(" · ")
    val summary = if (alert && status.isBlank()) pin.alertSummary.orEmpty().ifBlank { pin.alertHeadline.orEmpty() } else status
    Surface(shape = RoundedCornerShape(14.dp), color = colors.surface,
        border = BorderStroke(0.8.dp, colors.border)) {
        Column(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f).clickable(onClick = onDetail).heightIn(min = 48.dp).padding(vertical = 6.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(title, color = colors.ink, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    if (activity in listOf("idle", "waiting", "error", "done")) {
                        Text(tr("activity.$activity"), color = colors.azure, fontSize = 13.5.sp, fontWeight = FontWeight.Medium)
                    } else if (!alert && (pin.isWatching || pin.isListening)) Text(listOfNotNull(tr("activity.running"), if (pin.isWatching) tr("workspace.see") else null,
                        if (pin.isListening) tr("workspace.hear") else null).joinToString(" · "), color = colors.emerald, fontSize = 12.sp)
                    Text(summary.ifBlank { pin.stateLabel }, color = colors.muted, fontSize = 13.5.sp, maxLines = 3, overflow = TextOverflow.Ellipsis)
                }
                TextButton(onClick = onRemote) { Text(tr("wb.card_remote"), color = colors.azure) }
            }
            if (alert) Row {
                TextButton(onClick = onDetail) { Text(tr("workspace.evidence"), color = colors.azure) }
            }
        }
    }
}

private val fpsLabelRegex = Regex("^\\d+\\s*fps$", RegexOption.IGNORE_CASE)

@Composable
private fun WatchedTaskStreamCard(
    pin: CompanionPinSummary,
    thumbnail: RemotePinThumbnail?,
    appIconBase64: String?,
    rule: DingPinWatchRuleState?,
    colors: DingPinColors,
    onDetail: () -> Unit,
    onRemote: () -> Unit
) {
    val bot = rule?.live?.bot
    val title = pin.appName.ifBlank { pin.title }
    val unreadCount = maxOf(pin.unreadAlertCount, bot?.pending?.size ?: 0)
    val hasUnread = unreadCount > 0

    val hasBot = !bot?.id.isNullOrEmpty()
    val isPaused = (hasBot && bot?.paused == true) || rule?.focusPaused == true
    val isListening = pin.isListening
    val isActive = !isPaused && (hasBot || pin.isWatching || isListening || rule?.hasAnyActiveRule == true)

    val statusText: String
    val statusFg: Color
    val statusBg: Color
    val dotColor: Color
    when {
        isActive -> {
            statusText = tr(if (isListening) "workspace.hear" else "home.watching_on")
            statusFg = colors.emerald
            statusBg = colors.emeraldSoft
            dotColor = colors.emerald
        }
        isPaused -> {
            statusText = tr("activity.paused")
            statusFg = colors.muted
            statusBg = colors.recessed
            dotColor = colors.muted.copy(alpha = 0.6f)
        }
        else -> {
            statusText = tr("detail.status_standby")
            statusFg = colors.muted
            statusBg = colors.recessed
            dotColor = colors.muted.copy(alpha = 0.6f)
        }
    }

    val latestEntry = bot?.pending?.lastOrNull()
        ?: rule?.timelineItems?.lastOrNull { it.unread == true }
        ?: rule?.timelineItems?.lastOrNull()
    val timeText = latestEntry?.timeText.orEmpty()
    val entrySummary = latestEntry?.let { it.summary.ifBlank { it.headline } }
    val botSummary = listOfNotNull(bot?.focus, bot?.status).firstOrNull { it.isNotBlank() }
    val displaySummary = listOfNotNull(
        entrySummary,
        pin.alertSummary.takeIf { hasUnread },
        pin.alertHeadline.takeIf { hasUnread },
        botSummary,
        rule?.focus,
        rule?.workspaceStatus,
        pin.alertHeadline,
        pin.ocrSummary,
        pin.stateLabel
    )
        .map { it.trim() }
        .firstOrNull { it.isNotEmpty() && it != title && it != pin.appName && !fpsLabelRegex.matches(it) }
        ?: statusText

    val bitmap = rememberBase64Bitmap(thumbnail?.imageBase64)

    Surface(
        onClick = onDetail,
        color = colors.surface,
        shape = RoundedCornerShape(14.dp),
        border = BorderStroke(if (hasUnread) 1.dp else 0.8.dp, if (hasUnread) colors.azure.copy(alpha = 0.35f) else colors.border),
        shadowElevation = if (colors.isDark) 0.dp else 1.5.dp,
        modifier = Modifier.fillMaxWidth()
    ) {
        Row(
            modifier = Modifier.fillMaxWidth().padding(12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Box {
                if (bitmap != null) {
                    Image(
                        bitmap = bitmap,
                        contentDescription = null,
                        contentScale = ContentScale.Crop,
                        modifier = Modifier
                            .size(width = 76.dp, height = 52.dp)
                            .clip(RoundedCornerShape(10.dp))
                            .background(colors.recessed)
                    )
                } else {
                    Base64AppIcon(pin.iconBase64?.takeIf { it.isNotBlank() } ?: appIconBase64.orEmpty(), title, 48.dp)
                }
                Box(
                    Modifier
                        .align(Alignment.TopStart)
                        .padding(4.dp)
                        .size(9.dp)
                        .background(colors.surface, CircleShape)
                        .padding(1.5.dp)
                        .background(dotColor, CircleShape)
                )
                if (unreadCount > 0) {
                    Text(
                        text = if (unreadCount > 99) "99+" else unreadCount.toString(),
                        color = Color.White,
                        fontSize = 10.sp,
                        fontWeight = FontWeight.Bold,
                        modifier = Modifier
                            .align(Alignment.TopEnd)
                            .offset(x = 4.dp, y = (-4).dp)
                            .background(colors.vermilion, RoundedCornerShape(999.dp))
                            .padding(horizontal = 5.dp, vertical = 1.dp)
                    )
                }
            }

            Column(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    Row(
                        modifier = Modifier.weight(1f),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        Text(
                            text = title,
                            color = colors.ink,
                            fontSize = 14.5.sp,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f, fill = false)
                        )
                        Surface(color = statusBg, shape = RoundedCornerShape(999.dp)) {
                            Text(
                                text = statusText,
                                color = statusFg,
                                fontSize = 10.5.sp,
                                fontWeight = FontWeight.Medium,
                                maxLines = 1,
                                modifier = Modifier.padding(horizontal = 6.dp, vertical = 2.dp)
                            )
                        }
                    }
                    if (timeText.isNotEmpty()) {
                        Text(
                            text = timeText,
                            color = colors.muted,
                            fontSize = 11.sp,
                            maxLines = 1
                        )
                    }
                }
                if (pin.title.isNotBlank() && pin.title != title) {
                    Text(
                        text = pin.title,
                        color = colors.muted,
                        fontSize = 12.sp,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
                Text(
                    text = stripMarkdownForPreview(displaySummary),
                    color = if (hasUnread) colors.ink else colors.muted,
                    fontSize = 12.5.sp,
                    lineHeight = 17.sp,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis
                )
            }

            Surface(
                onClick = onRemote,
                color = colors.azureSoft,
                contentColor = colors.azure,
                shape = RoundedCornerShape(12.dp),
                modifier = Modifier.size(48.dp)
            ) {
                Column(
                    modifier = Modifier.fillMaxSize().padding(horizontal = 2.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.Center
                ) {
                    Icon(Icons.Rounded.DesktopMac, contentDescription = "$title · ${tr("wb.card_remote")}", modifier = Modifier.size(16.dp))
                    Text(tr("wb.card_remote_short"), fontSize = 10.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
                }
            }
        }
    }
}

@Composable
private fun CandidateAppTile(candidate: DingPinCandidateWindow, count: Int, icon: String?, enabled: Boolean, onClick: () -> Unit) {
    val colors = LocalDingPinColors.current
    Surface(onClick = onClick, enabled = enabled, color = colors.recessed, shape = RoundedCornerShape(12.dp)) {
        Column(Modifier.padding(vertical = 10.dp, horizontal = 4.dp), horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Box(Modifier.width(60.dp), contentAlignment = Alignment.Center) {
                Base64AppIcon(candidate.iconBase64 ?: icon, candidate.appName, 44.dp)
                if (count > 1) {
                    Text(count.toString(), color = colors.ctaInk, fontSize = 11.sp, fontWeight = FontWeight.Bold,
                        modifier = Modifier.align(Alignment.TopEnd).background(colors.azure, CircleShape).padding(4.dp))
                }
            }
            Text(candidate.appName, color = colors.ink, fontSize = 14.sp, fontWeight = FontWeight.Medium,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(if (candidate.alreadyPinned) tr("home.already_pinned") else " ", color = colors.emerald,
                fontSize = 11.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

@Composable
internal fun Base64AppIcon(
    base64: String?,
    fallbackName: String,
    size: Dp
) {
    val colors = LocalDingPinColors.current
    val bitmap = rememberBase64Bitmap(base64)
    if (bitmap != null) {
        Image(
            bitmap = bitmap,
            contentDescription = fallbackName,
            contentScale = ContentScale.Fit,
            modifier = Modifier
                .size(size)
                .clip(RoundedCornerShape(size * 0.26f))
        )
    } else {
        Box(
            modifier = Modifier
                .size(size)
                .clip(RoundedCornerShape(size * 0.26f))
                .background(colors.azureSoft),
            contentAlignment = Alignment.Center
        ) {
            Text(
                text = fallbackName.take(1).uppercase().ifEmpty { "A" },
                color = colors.azure,
                fontSize = (size.value * 0.44f).sp,
                fontWeight = FontWeight.Medium
            )
        }
    }
}

@Composable
internal fun rememberBase64Bitmap(base64: String?): ImageBitmap? {
    return remember(base64) {
        if (base64.isNullOrBlank()) return@remember null
        runCatching {
            val bytes = Base64.decode(base64, Base64.DEFAULT)
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size)?.asImageBitmap()
        }.getOrNull()
    }
}
