package app.dingpin.remote.ui.screens

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.dingpin.remote.ui.theme.*
import ren.onekb.openuu.*

@Composable private fun studioPaper() = LocalDingPinColors.current.canvas
@Composable private fun studioMuted() = LocalDingPinColors.current.muted
@Composable private fun card() = LocalDingPinColors.current.surface
@Composable private fun signal() = LocalDingPinColors.current.azure

private enum class Tool(val title: String) {
    More("desk.more"), Tasks("workspace.windows"), Bots("desk.bots"), Notes("studio.notes"),
    Flows("studio.flows"), Options("desk.options")
}

@Composable
internal fun AppChatDialog(vm: OpenUUViewModel) {
    val item = vm.studioTarget ?: return
    val snapshot by vm.studio.collectAsState()
    val state = snapshot ?: return
    val colors = LocalDingPinColors.current
    BackHandler(enabled = true) { vm.closeChat() }
    Box(
        Modifier
            .fillMaxSize()
            .background(colors.canvas)
            .clickable(indication = null, interactionSource = remember { MutableInteractionSource() }) {}
    ) {
        StudioPanel(vm, state, item)
    }
}

@Composable
private fun QuestionBubble(text: String) {
    val colors = LocalDingPinColors.current
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
        Surface(
            shape = RoundedCornerShape(18.dp, 18.dp, 4.dp, 18.dp),
            color = colors.azureSoft,
            contentColor = colors.ink
        ) {
            SelectionContainer { Text(text, Modifier.widthIn(max = 310.dp).padding(horizontal = 15.dp, vertical = 11.dp), fontSize = 15.5.sp) }
        }
    }
}

@Composable
private fun DeskRow(icon: ImageVector, title: String, detail: String = "", onClick: () -> Unit) {
    Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).clickable(onClick = onClick)
        .heightIn(min = 56.dp).padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Icon(icon, null, Modifier.size(21.dp)); Text(title, Modifier.weight(1f), fontSize = 16.sp)
        if (detail.isNotEmpty()) Text(detail, Modifier.widthIn(max = 126.dp), color = studioMuted(), maxLines = 1, overflow = TextOverflow.Ellipsis)
        Icon(Icons.Rounded.ChevronRight, null, Modifier.size(20.dp), tint = studioMuted())
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun StudioPanel(vm: OpenUUViewModel, s: StudioState, item: StudioTarget) {
    val colors = LocalDingPinColors.current
    val ink = colors.ink
    val focus = LocalFocusManager.current
    val allPins by vm.watchedPins.collectAsState()
    val rules by vm.watchRules.collectAsState()
    val apps by vm.remoteApps.collectAsState()
    val app = apps.firstOrNull { it.bundleId.equals(item.bundle, true) }
    val pins = allPins.filter { !it.isFullDesktop && it.bundleID.equals(item.bundle, true) }
    val pin = pins.firstOrNull(item::matches)
    val source = pin?.id.orEmpty()
    val windows = (app?.windows.orEmpty() + pins.mapNotNull { p -> p.windowId?.let { AppWindowBrief(it.toInt(), p.title) } })
        .filter { it.windowId != 0 && it.windowId != OpenUUConstants.FULL_DESKTOP_WINDOW_ID }.distinctBy { it.windowId }
    val title = windows.firstOrNull { it.windowId == item.window }?.title ?: tr("remote.window_unavailable")
    val available = item.resolve(apps) != null || (pin != null && item.pid == 0L)
    val selected = s.windows.firstOrNull { it.id == source }
    val turns = s.turns.filter { turn -> pins.any { it.id == turn.pin } }
    val plans = s.plans.filter { plan -> pins.any { it.id == plan.source } }
    val draft = remember(s.nonce, item.key) { vm.studioDraft(item.key) }
    var tool by remember { mutableStateOf<Tool?>(null) }
    var recipe by remember { mutableStateOf<StudioRecipe?>(null) }
    var note by remember { mutableStateOf<StudioNote?>(null) }
    var removing by remember { mutableStateOf("") }
    var trigger by remember(source) { mutableStateOf("") }
    var target by remember(source) { mutableStateOf("") }
    var action by remember { mutableStateOf("raise") }
    fun show(next: Tool) { focus.clearFocus(); tool = next }
    val model = draft.model.ifEmpty { s.models.firstOrNull().orEmpty() }
    val state = rememberLazyListState()
    LaunchedEffect(turns.lastOrNull(), draft.pending) {
        if (draft.pending.isNotEmpty()) state.scrollToItem(turns.size)
        else if (turns.isNotEmpty()) state.scrollToItem(turns.lastIndex)
    }
    CompositionLocalProvider(LocalContentColor provides ink) {
        Column(
            Modifier
                .fillMaxSize()
                .statusBarsPadding()
                .navigationBarsPadding()
                .imePadding()
                .padding(horizontal = 14.dp),
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            Row(Modifier.fillMaxWidth().padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                IconButton(onClick = vm::closeChat) { Icon(Icons.AutoMirrored.Rounded.ArrowBack, tr("ws.overlay_back"), tint = ink) }
                Base64AppIcon(app?.iconPngB64 ?: pin?.iconBase64, item.name, 34.dp)
                Column(Modifier.weight(1f).clickable(enabled = windows.size > 1 && s.status == "trusted") { show(Tool.Tasks) }.heightIn(min = 48.dp),
                    verticalArrangement = Arrangement.Center) {
                    Text(item.name, fontSize = 17.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        if (!selected?.run.isNullOrEmpty()) {
                            Box(Modifier.size(7.dp).background(if (selected?.active == true) colors.emerald else colors.amber, CircleShape))
                            Spacer(Modifier.width(6.dp))
                        }
                        Text(title, Modifier.weight(1f, false), color = colors.muted, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        if (windows.size > 1) Icon(Icons.Rounded.ExpandMore, tr("workspace.windows"), Modifier.size(16.dp), tint = colors.muted)
                    }
                }
                Surface(onClick = { vm.openChatRemote(item) }, enabled = available, color = colors.surface, contentColor = if (available) ink else colors.muted,
                    shape = RoundedCornerShape(12.dp), border = BorderStroke(1.dp, colors.border)) {
                    Box(Modifier.size(44.dp), contentAlignment = Alignment.Center) {
                        Icon(Icons.Rounded.DesktopMac, item.name + " · " + tr("wb.card_remote"), modifier = Modifier.size(20.dp))
                    }
                }
            }
            HorizontalDivider(color = colors.border, thickness = 0.8.dp)
            if (s.status != "trusted") {
                val wait = tr("desk.wait")
                Column(Modifier.verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
                    Text(tr("desk.first"), fontSize = 20.sp, fontWeight = FontWeight.Bold)
                    Text(tr("desk.reason"), color = colors.muted)
                    Text(s.fingerprint, fontSize = 18.sp, letterSpacing = 2.sp)
                    TextButton(onClick = { vm.studioCommand("request"); vm.showToast(wait) }) { Text(tr("desk.confirm"), color = colors.azure) }
                }
                return@Column
            }
            if (plans.any { it.approval.isNotEmpty() }) TextButton(onClick = { show(Tool.Flows) }) { Text(tr("desk.approvals"), color = colors.azure) }
            if (turns.isEmpty() && draft.pending.isEmpty()) {
                Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 4.dp, vertical = 24.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text(item.name, fontSize = 26.sp, fontWeight = FontWeight.Bold)
                    Text(tr("desk.greeting"), color = colors.muted, fontSize = 14.5.sp, modifier = Modifier.padding(bottom = 8.dp))
                    listOf("desk.summarize" to Icons.Rounded.Description, "desk.explain" to Icons.Rounded.Search, item.reminder to Icons.Rounded.Notifications).forEach { (key, icon) ->
                        val label = tr(key)
                        Surface(
                            onClick = {
                                draft.text = label
                                val readyNow = available && !s.busy && draft.pending.isEmpty()
                                if (readyNow) {
                                    if (!StudioMessage(label).watch && label != L10n.t(item.reminder) && model.isEmpty()) show(Tool.Options)
                                    else { focus.clearFocus(); vm.sendStudio(item, model) }
                                }
                            },
                            color = colors.surface,
                            contentColor = ink,
                            shape = RoundedCornerShape(14.dp),
                            border = BorderStroke(0.9.dp, colors.border)
                        ) {
                            Row(Modifier.fillMaxWidth().heightIn(min = 56.dp).padding(horizontal = 14.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                                Box(
                                    Modifier.size(34.dp).background(colors.azureSoft, RoundedCornerShape(9.dp)),
                                    contentAlignment = Alignment.Center
                                ) {
                                    Icon(icon, null, tint = colors.azure, modifier = Modifier.size(18.dp))
                                }
                                Text(label, Modifier.weight(1f), fontSize = 15.sp, fontWeight = FontWeight.Medium)
                                Icon(Icons.Rounded.NorthWest, null, modifier = Modifier.size(16.dp), tint = colors.muted)
                            }
                        }
                    }
                }
            } else {
                LazyColumn(Modifier.weight(1f).fillMaxWidth(), state = state, contentPadding = PaddingValues(vertical = 16.dp),
                    verticalArrangement = Arrangement.spacedBy(16.dp)) {
                    items(turns.size) { i ->
                        val turn = turns[i]
                        if (windows.size > 1) Text(s.windows.firstOrNull { it.id == turn.pin }?.name.orEmpty(), color = colors.muted, fontSize = 12.sp)
                        QuestionBubble(turn.question)
                        Spacer(Modifier.height(14.dp))
                        SelectionContainer { Text(turn.answer, fontSize = 15.5.sp, lineHeight = 24.sp) }
                        TextButton(onClick = { note = StudioNote("", turn.question.take(80), turn.answer) }) {
                            Icon(Icons.Rounded.BookmarkBorder, null, Modifier.size(17.dp), tint = colors.muted)
                            Spacer(Modifier.width(4.dp))
                            Text(tr("desk.saveNote"), color = colors.muted)
                        }
                    }
                    item {
                        if (draft.pending.isNotEmpty()) QuestionBubble(draft.pending)
                        if (draft.pending.isNotEmpty()) Text(tr("workspace.analyzing"), color = studioMuted(), modifier = Modifier.padding(top = 12.dp))
                    }
                }
            }
            if (!available || draft.failed) {
                Text(tr(if (available) "studio.failed" else "remote.window_unavailable"), color = colors.vermilion, fontSize = 12.5.sp, modifier = Modifier.padding(bottom = 4.dp))
            }
            rules[source]?.live?.bot?.takeIf { it.id.isNotEmpty() }?.let { live ->
                Surface(
                    onClick = { vm.closeChat(); if (vm.inRemoteWorkspace.value) vm.exitRemoteToMonitor(); vm.openPinDetail(source) },
                    color = colors.emeraldSoft,
                    shape = RoundedCornerShape(999.dp),
                    modifier = Modifier.padding(bottom = 4.dp)
                ) {
                    Row(
                        Modifier.padding(horizontal = 12.dp, vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        Box(Modifier.size(6.dp).background(colors.emerald, CircleShape))
                        Text(live.status, color = colors.emerald, fontSize = 12.sp, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
            Text(tr(if (pin == null) "desk.attach" else "studio.privacy"), color = colors.muted, fontSize = 11.5.sp)
            Surface(
                Modifier.fillMaxWidth().padding(top = 6.dp, bottom = 10.dp),
                shape = RoundedCornerShape(24.dp),
                color = colors.surface,
                contentColor = ink,
                border = BorderStroke(1.dp, colors.borderStrong)
            ) {
                Row(Modifier.padding(horizontal = 6.dp, vertical = 5.dp).heightIn(min = 46.dp), verticalAlignment = Alignment.CenterVertically) {
                    IconButton(onClick = { show(Tool.More) }) { Icon(Icons.Rounded.Add, tr("desk.more"), Modifier.size(24.dp), tint = colors.muted) }
                    BasicTextField(value = draft.text, onValueChange = { if (it.length <= 2000) draft.text = it },
                        modifier = Modifier.weight(1f).padding(horizontal = 4.dp, vertical = 8.dp), maxLines = 5,
                        cursorBrush = SolidColor(signal()), textStyle = TextStyle(color = ink, fontSize = 15.5.sp, lineHeight = 22.sp),
                        decorationBox = { field ->
                            if (draft.text.isEmpty()) Text(tr("desk.ask"), color = studioMuted(), fontSize = 15.5.sp)
                            field()
                        })
                    val ready = available && draft.text.isNotBlank() && !s.busy && draft.pending.isEmpty()
                    IconButton(enabled = ready, onClick = {
                        if (!StudioMessage(draft.text).watch && draft.text != L10n.t(item.reminder) && model.isEmpty()) show(Tool.Options)
                        else { focus.clearFocus(); vm.sendStudio(item, model) }
                    }) {
                        Box(Modifier.size(36.dp).background(if (ready) colors.ctaStart else colors.recessed, CircleShape), contentAlignment = Alignment.Center) {
                            Icon(Icons.Rounded.ArrowUpward, tr("btn.send"), tint = if (ready) colors.ctaInk else studioMuted(), modifier = Modifier.size(20.dp))
                        }
                    }
                }
            }
        }
    }
    val panel = tool
    if (panel != null) {
        ModalBottomSheet(onDismissRequest = { tool = null }, containerColor = card(), contentColor = ink,
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), shape = RoundedCornerShape(topStart = 26.dp, topEnd = 26.dp)) {
            Column(Modifier.fillMaxWidth().imePadding().verticalScroll(rememberScrollState()).padding(start = 22.dp, end = 22.dp, bottom = 24.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(tr(panel.title), Modifier.weight(1f), fontSize = 20.sp, fontWeight = FontWeight.Bold)
                    IconButton(onClick = { tool = null }) { Icon(Icons.Rounded.Close, tr("btn.close")) }
                }
                if (s.result.isNotBlank() && s.result != "failed" && panel in listOf(Tool.Bots, Tool.Notes, Tool.Flows)) Text(tr("studio." + s.result), color = signal())
                if (s.result == "failed") Text(tr("studio.failed"), color = MaterialTheme.colorScheme.error)
                when (panel) {
                    Tool.More -> {
                        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            listOf(Tool.Tasks to Icons.Rounded.Visibility, Tool.Bots to Icons.Rounded.SmartToy, Tool.Notes to Icons.Rounded.Description).forEach { (item, icon) ->
                                Column(Modifier.weight(1f).clip(RoundedCornerShape(16.dp)).background(colors.recessed).clickable { show(item) }
                                    .padding(horizontal = 4.dp, vertical = 16.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                    Icon(icon, null, tint = colors.azure); Text(tr(item.title), fontSize = 13.sp, maxLines = 2)
                                }
                            }
                        }
                        DeskRow(Icons.Rounded.AutoAwesome, tr("workspace.skills"), s.skills[draft.skill].orEmpty()) { show(Tool.Options) }
                        DeskRow(Icons.Rounded.Memory, tr("studio.model"), model.ifEmpty { tr("studio.default") }) { show(Tool.Options) }
                        DeskRow(Icons.Rounded.AccountTree, tr("studio.flows")) { show(Tool.Flows) }
                    }
                    Tool.Tasks -> windows.forEach { win ->
                        DeskRow(Icons.Rounded.DesktopMac, win.title.ifEmpty { item.name }, if (item.window == win.windowId) "✓" else "") {
                            tool = null; vm.openChat(item.bundle, item.name, win.windowId)
                        }
                    }
                    Tool.Options -> {
                        StudioOptions(s, draft.model, draft.skill, { draft.model = it }, { draft.skill = it })
                        Text(tr("studio.privacy"), color = studioMuted(), fontSize = 13.sp)
                    }
                    Tool.Bots -> {
                        Text(title, color = colors.muted)
                        Text(tr("studio.privacy"), style = MaterialTheme.typography.bodySmall)
                        Button(onClick = { recipe = StudioRecipe("", "", "page", "", "", "") }) { Text(tr("studio.new") + " Bot") }
                        (s.recipes + s.presets).forEach { bot ->
                            val custom = bot.id != bot.preset
                            HorizontalDivider(); Text(bot.name, fontWeight = FontWeight.SemiBold)
                            if (bot.text.isNotEmpty()) Text(bot.text)
                            Row {
                                TextButton(onClick = { vm.sendStudio(item, model, bot.id); tool = null },
                                    enabled = available && selected?.run.isNullOrEmpty() && !s.busy && draft.pending.isEmpty()) { Text(tr("btn.start")) }
                                TextButton(onClick = { recipe = bot.copy(id = "", text = if (custom) bot.text else "") }) { Text(tr("btn.copy")) }
                                if (custom) {
                                    TextButton(onClick = { recipe = bot }) { Text(tr("workspace.edit")) }
                                    TextButton(onClick = { removing = bot.id }) { Text(tr("btn.delete")) }
                                }
                            }
                        }
                    }
                    Tool.Notes -> {
                        Button(onClick = { note = StudioNote("", "", "") }) { Text(tr("studio.new")) }
                        s.notes.forEach { item ->
                            HorizontalDivider(); Text(item.name, fontWeight = FontWeight.SemiBold)
                            SelectionContainer { Text(item.text) }
                            Row {
                                TextButton(onClick = { note = item }) { Text(tr("workspace.edit")) }
                                TextButton(onClick = { removing = item.id }) { Text(tr("btn.delete")) }
                            }
                        }
                    }
                    Tool.Flows -> {
                        Text(if (selected?.run.isNullOrEmpty()) tr("studio.needTask") else title)
                        Text(tr("studio.hint"), style = MaterialTheme.typography.bodySmall)
                        plans.forEach { plan ->
                            val names = s.windows.associate { it.id to it.name }
                            HorizontalDivider(); Text("${names[plan.source]} → ${names[plan.target]}", fontWeight = FontWeight.SemiBold)
                            Text(plan.text + " · " + tr("studio." + plan.action))
                            if (plan.approval.isNotBlank()) {
                                Text(plan.evidence)
                                Row {
                                    Button(onClick = { vm.studioCommand("approve", "id" to plan.approval) }) { Text(tr("studio.approve")) }
                                    TextButton(onClick = { vm.studioCommand("reject", "id" to plan.approval) }) { Text(tr("studio.reject")) }
                                }
                            } else TextButton(onClick = { vm.studioCommand("cancel", "id" to plan.id) }) { Text(tr("btn.cancel")) }
                        }
                        HorizontalDivider()
                        StudioInput("studio.trigger", trigger, 80) { trigger = it }
                        val targets = s.windows.filter { it.active && it.id != source }.associate { it.id to it.name }
                        StudioChoice(tr("studio.target"), target, targets) { target = it }
                        StudioChoice(tr("studio.flows"), action, mapOf("raise" to tr("studio.raise"), "refresh" to tr("studio.refresh"))) { action = it }
                        Button(onClick = { vm.studioCommand("plan", "pin" to source, "run" to selected?.run.orEmpty(), "target" to target,
                            "text" to trigger, "action" to action) }, enabled = selected?.active == true && selected.run.isNotEmpty() && target in targets && trigger.isNotBlank()) { Text(tr("btn.start")) }
                    }
                }
            }
        }
    }
    recipe?.let { StudioEditor(vm, s, it, false) { recipe = null } }
    note?.let { StudioEditor(vm, s, StudioRecipe(it.id, it.name, "", it.text, "", ""), true) { note = null } }
    if (removing.isNotEmpty()) AlertDialog(onDismissRequest = { removing = "" }, title = { Text(tr("btn.delete")) },
        confirmButton = { TextButton(onClick = { vm.studioCommand(if (tool == Tool.Bots) "deleteBot" else "deleteNote", "id" to removing); removing = "" }) { Text(tr("btn.delete")) } },
        dismissButton = { TextButton(onClick = { removing = "" }) { Text(tr("btn.cancel")) } })
}

@Composable
private fun StudioChoice(label: String, selected: String, options: Map<String, String>, choose: (String) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(LocalDingPinColors.current.recessed).clickable(enabled = options.isNotEmpty()) { open = true }
            .heightIn(min = 52.dp).padding(12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(label, fontWeight = FontWeight.Medium)
            Text(options[selected] ?: "—", Modifier.weight(1f), color = studioMuted(), maxLines = 2, overflow = TextOverflow.Ellipsis)
            Icon(Icons.Rounded.ExpandMore, null, Modifier.size(18.dp))
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            options.forEach { (key, name) -> DropdownMenuItem(text = { Text(name) }, onClick = { choose(key); open = false }) }
        }
    }
}

@Composable
private fun StudioOptions(s: StudioState, model: String, skill: String, chooseModel: (String) -> Unit, chooseSkill: (String) -> Unit) {
    if (s.models.isEmpty() && !s.customModel) Text(tr("studio.noModel")) else {
        var entering by remember { mutableStateOf(false) }
        var other by remember { mutableStateOf("") }
        val options = mapOf("" to tr("studio.default")) + (s.models + model).filter { it.isNotEmpty() }.associateWith { it } +
            (if (s.customModel) mapOf("+" to tr("studio.modelID")) else emptyMap())
        StudioChoice(tr("studio.model"), model, options) { if (it == "+") { other = ""; entering = true } else chooseModel(it) }
        if (entering) AlertDialog(onDismissRequest = { entering = false }, title = { Text(tr("studio.modelID")) },
            text = { StudioInput("studio.model", other, 120) { other = it } }, confirmButton = {
                TextButton(onClick = { chooseModel(other.trim()); entering = false }, enabled = other.isNotBlank()) { Text(tr("btn.done")) }
            }, dismissButton = { TextButton(onClick = { entering = false }) { Text(tr("btn.cancel")) } })
    }
    StudioChoice(tr("workspace.skills"), skill, mapOf("" to "—") + s.skills, chooseSkill)
}

@Composable
private fun StudioInput(label: String, value: String, limit: Int, edit: (String) -> Unit) {
    OutlinedTextField(value, { if (it.length <= limit || it.length < value.length) edit(it) }, label = { Text(tr(label)) },
        modifier = Modifier.fillMaxWidth(), maxLines = 8, isError = value.length > limit)
}

@Composable
private fun StudioEditor(vm: OpenUUViewModel, s: StudioState, item: StudioRecipe, note: Boolean, close: () -> Unit) {
    var name by remember { mutableStateOf(item.name) }
    var text by remember { mutableStateOf(item.text) }
    var preset by remember { mutableStateOf(item.preset) }
    var model by remember { mutableStateOf(item.model) }
    var skill by remember { mutableStateOf(item.skill) }
    val limit = if (note) 3000 else 180
    AlertDialog(onDismissRequest = close, title = { Text(if (note) tr("studio.notes") else "Bot") }, text = {
        Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            StudioInput("studio.name", name, if (note) 80 else 48) { name = it }
            if (!note) {
                StudioChoice("Bot", preset, s.presets.associate { it.id to it.name }) { preset = it }
                StudioOptions(s, model, skill, { model = it }, { skill = it })
            }
            StudioInput(if (note) "studio.notes" else "studio.keywords", text, limit) { text = it }
            Text("${text.length} / $limit", style = MaterialTheme.typography.bodySmall)
        }
    }, confirmButton = {
        TextButton(onClick = {
            vm.studioCommand(if (note) "saveNote" else "saveBot", "id" to item.id, "name" to name, "text" to text,
                "preset" to preset, "model" to model, "skill" to skill)
            close()
        }, enabled = text.length <= limit && (if (note) text else name).isNotBlank()) { Text(tr("btn.save")) }
    }, dismissButton = { TextButton(onClick = close) { Text(tr("btn.cancel")) } })
}
