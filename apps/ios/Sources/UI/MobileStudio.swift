import SwiftUI

@Observable final class StudioDraft {
    var text = ""
    var pending = ""
    var model = ""
    var skill = ""
    var serial = 0
    var failed = false
    func update(_ state: StudioState) {
        guard !pending.isEmpty, state.serial >= serial, !state.busy else { return }
        failed = state.result == "failed"
        if failed && text.isEmpty { text = pending }
        pending = ""
    }
}

struct MobileStudio: View {
    let vm: MobileSessionViewModel
    let state: StudioState
    let item: StudioTarget
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool
    @State private var tool: Tool?
    @State private var chatNote: StudioNote?
    @State private var target = ""
    @State private var trigger = ""
    @State private var action = "raise"
    @State private var recipe: StudioRecipe?
    @State private var note: StudioNote?
    @State private var removing = ""
    private let l = L10nStore.shared
    private enum Tool: String, Identifiable {
        case more = "desk.more", tasks = "workspace.windows", bots = "desk.bots", notes = "studio.notes"
        case flows = "studio.flows", options = "desk.options"
        var id: String { rawValue }
    }
    private var palette: DingPinMobilePalette { .palette(for: scheme) }
    private var draft: StudioDraft { vm.studioDraft(item.key) }
    private var app: RemoteAppSummary? { vm.remoteApps.first { $0.bundle_id.lowercased() == item.key } }
    private var pins: [CompanionPinSummary] { vm.watchedPins.filter { $0.bundleID.lowercased() == item.key && $0.isFullDesktop != true } }
    private var pin: CompanionPinSummary? { pins.first(where: item.matches) }
    private var source: String { pin?.id ?? "" }
    private var selected: StudioWindow? { state.windows.first { $0.id == source } }
    private var windows: [AppWindowBrief] {
        var list = app?.windows ?? []
        for pin in pins {
            if let wid = pin.windowId, wid != 0, !list.contains(where: { $0.id == wid }) { list.append(.init(window_id: wid, title: pin.title)) }
        }
        return list
    }
    private var title: String { windows.first { $0.id == item.window }?.title ?? l.t("remote.window_unavailable") }
    private var model: String { draft.model.isEmpty ? state.models.first ?? "" : draft.model }
    private var turns: [StudioTurn] { state.turns.filter { turn in pins.contains { $0.id == turn.pin } } }
    private var plans: [StudioPlan] { state.plans.filter { plan in pins.contains { $0.id == plan.source } } }
    private var approved: Bool { state.status == "trusted" }
    private var available: Bool { item.resolve(vm.remoteApps) != nil || (pin != nil && item.pid == nil) }
    private func name(_ id: String) -> String { state.windows.first { $0.id == id }?.name ?? "—" }
    private func show(_ page: Tool) { focused = false; tool = page }

    var body: some View {
        VStack(spacing: 0) {
            header
            EngravedLine()
            if !approved { enrollment }
            else {
                if plans.contains(where: { !$0.approval.isEmpty }) {
                    Button(l.t("desk.approvals")) { show(.flows) }.frame(minHeight: 44)
                }
                if turns.isEmpty && draft.pending.isEmpty { welcome } else { messages }
                if !available || draft.failed {
                    Text(l.t(available ? "studio.failed" : "remote.window_unavailable")).font(.footnote).foregroundStyle(palette.vermilion)
                }
                composer
            }
        }.foregroundStyle(palette.ink).tint(palette.azure)
            .background { BrushedReelBackdrop(isDark: palette.isDark).ignoresSafeArea() }
            .sheet(item: $tool) { page in
                NavigationStack {
                    Group { if page == .more { more } else { management(page) } }
                        .navigationTitle(l.t(page.rawValue)).navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(l.t("btn.close")) { tool = nil } } }
                }.presentationDetents(page == .more || page == .tasks ? [.medium, .large] : [.large])
                    .presentationDragIndicator(.visible).tint(palette.azure)
            }
            .onChange(of: item) { target = ""; trigger = "" }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Button { vm.studioTarget = nil } label: { Image(systemName: "chevron.backward").frame(width: 44, height: 44).contentShape(Rectangle()) }
                .accessibilityLabel(l.t("ws.overlay_back"))
            Button { show(.tasks) } label: {
                HStack(spacing: 10) {
                    Base64AppIconBadge(base64: app?.icon_png_b64 ?? pin?.iconBase64, fallbackName: item.name, size: 34, palette: palette)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).font(.headline).lineLimit(1)
                        HStack(spacing: 5) {
                            if selected?.run.isEmpty == false { Circle().fill(selected?.active == true ? palette.emerald : palette.amber).frame(width: 6, height: 6) }
                            Text(title).lineLimit(1); if windows.count > 1 { Image(systemName: "chevron.down") }
                        }.font(.caption).foregroundStyle(palette.muted)
                    }
                }.frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).contentShape(Rectangle())
            }.disabled(!approved || windows.count < 2)
            Button { vm.openChatRemote(item) } label: {
                Image(systemName: "desktopcomputer").font(.title3).frame(width: 44, height: 44)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(palette.border, lineWidth: 0.8))
            }.disabled(!available).accessibilityLabel(item.name + " · " + l.t("wb.card_remote"))
        }.buttonStyle(.plain).padding(.trailing, 12).padding(.vertical, 8)
    }

    private var welcome: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(item.name).font(.title.bold())
                Text(l.t("desk.greeting")).font(.body).foregroundStyle(palette.muted).padding(.bottom, 8)
                ForEach(["desk.summarize", "desk.explain", item.reminder], id: \.self) { key in
                    let labelText = l.t(key)
                    Button {
                        draft.text = labelText
                        let readyNow = available && !state.busy && draft.pending.isEmpty
                        if readyNow {
                            if !StudioMessage(labelText).watch && labelText != l.t(item.reminder) && model.isEmpty { show(.options) }
                            else { focused = false; vm.sendStudio(item, model: model) }
                        } else {
                            focused = true
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: key == item.reminder ? "bell" : key == "desk.explain" ? "text.magnifyingglass" : "text.alignleft")
                                .foregroundStyle(palette.azure)
                                .frame(width: 34, height: 34)
                                .background(palette.azureSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            Text(labelText).multilineTextAlignment(.leading); Spacer()
                            Image(systemName: "arrow.up.left").font(.caption).foregroundStyle(palette.muted)
                        }
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .frame(minHeight: 56)
                        .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(palette.border, lineWidth: 0.8))
                    }.buttonStyle(.plain)
                }
            }.padding(.top, 32).padding(.horizontal, 18)
        }.scrollDismissesKeyboard(.interactively)
    }
    private func bubble(_ text: String) -> some View {
        Text(text).textSelection(.enabled).padding(.horizontal, 15).padding(.vertical, 11)
            .background(palette.azureSoft, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
    private var messages: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(Array(turns.enumerated()), id: \.offset) { _, turn in
                        if windows.count > 1 { Text(name(turn.pin)).font(.caption).foregroundStyle(palette.muted) }
                        bubble(turn.question)
                        Text(turn.answer).textSelection(.enabled).lineSpacing(4)
                        Button { chatNote = StudioNote(id: "", name: String(turn.question.prefix(80)), text: turn.answer) } label: {
                            Label(l.t("desk.saveNote"), systemImage: "bookmark").font(.footnote).foregroundStyle(palette.muted).frame(minHeight: 44)
                        }
                    }
                    if !draft.pending.isEmpty { bubble(draft.pending) }
                    if !draft.pending.isEmpty { ProgressView(l.t("workspace.analyzing")) }
                    Color.clear.frame(height: 2).id("latest")
                }.padding(16)
            }.scrollDismissesKeyboard(.interactively)
                .onChange(of: turns, initial: true) { reader.scrollTo("latest", anchor: .bottom) }
                .onChange(of: draft.pending) { reader.scrollTo("latest", anchor: .bottom) }
        }
        .sheet(item: $chatNote) { item in noteEditor(item) }
    }
    private var composer: some View {
        @Bindable var draft = draft
        let ready = available && !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !state.busy && draft.pending.isEmpty
        return VStack(spacing: 0) {
            if let info = vm.watchRules[source]?.live?.bot, !info.id.isEmpty {
                Button { vm.studioTarget = nil; if vm.route == .remote { vm.exitRemoteToHome() }; vm.openPinDetail(source) } label: {
                    HStack(spacing: 6) {
                        Circle().fill(palette.emerald).frame(width: 6, height: 6)
                        Text(info.status).font(.caption.weight(.medium)).lineLimit(1)
                    }
                    .foregroundStyle(palette.emerald)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(palette.emeraldSoft, in: Capsule())
                }
                .padding(.top, 4)
            }
            Text(l.t(pin == nil ? "desk.attach" : "studio.privacy")).font(.caption2).foregroundStyle(palette.muted).padding(.top, 6)
            HStack(spacing: 4) {
                Button { show(.more) } label: { Image(systemName: "plus").font(.title3).foregroundStyle(palette.muted).frame(width: 44, height: 44) }
                    .accessibilityLabel(l.t("desk.more"))
                TextField(l.t("desk.ask"), text: $draft.text, axis: .vertical).lineLimit(1...5).focused($focused)
                    .textFieldStyle(.plain).tint(palette.azure)
                    .onChange(of: draft.text) { _, text in if text.count > 2000 { draft.text = String(text.prefix(2000)) } }
                Button {
                    if !StudioMessage(draft.text).watch && draft.text != l.t(item.reminder) && model.isEmpty { show(.options) }
                    else { focused = false; vm.sendStudio(item, model: model) }
                } label: {
                    Image(systemName: "arrow.up").font(.headline).frame(width: 36, height: 36)
                        .foregroundStyle(ready ? palette.ctaInk : palette.muted)
                        .background(ready ? palette.ctaStart : palette.recessed, in: Circle()).frame(width: 44, height: 44)
                }.accessibilityLabel(l.t("btn.send")).disabled(!ready)
            }.buttonStyle(.plain).padding(6)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(palette.borderStrong, lineWidth: 1))
                .padding(12)
        }
    }
    private var enrollment: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(l.t("desk.reason")).foregroundStyle(palette.muted)
                Text(state.fingerprint).font(.title2.monospaced().weight(.semibold)).tracking(2)
                Button { vm.studioCommand("request"); tool = nil; vm.showToast(l.t("desk.wait")) } label: {
                    Text(l.t("desk.confirm")).frame(maxWidth: .infinity, minHeight: 36)
                }.buttonStyle(.borderedProminent)
            }.padding(22)
        }
    }
    private var more: some View {
        ScrollView {
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    tile(.tasks, "eye"); tile(.bots, "sparkles"); tile(.notes, "note.text")
                }.padding(.bottom, 10)
                row(.options, "wand.and.stars", l.t("workspace.skills"), state.skills[draft.skill] ?? "")
                row(.options, "cpu", l.t("studio.model"), model.isEmpty ? l.t("studio.default") : model)
                row(.flows, "arrow.triangle.branch", l.t("studio.flows"))
            }.padding(18)
        }
    }
    private func tile(_ item: Tool, _ icon: String) -> some View {
        Button { show(item) } label: {
            VStack(spacing: 10) {
                Image(systemName: icon).font(.title3)
                Text(l.t(item.rawValue)).font(.footnote.weight(.medium)).multilineTextAlignment(.center)
            }.frame(maxWidth: .infinity, minHeight: 88).background(palette.ink.opacity(0.045), in: RoundedRectangle(cornerRadius: 16))
        }.buttonStyle(.plain)
    }
    private func row(_ item: Tool, _ icon: String, _ title: String, _ detail: String = "") -> some View {
        Button { show(item) } label: {
            HStack {
                Label(title, systemImage: icon); Spacer()
                Text(detail).font(.footnote).lineLimit(1).foregroundStyle(palette.muted)
                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(palette.muted)
            }.frame(minHeight: 46).padding(.horizontal, 6).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    private func noteEditor(_ item: StudioNote) -> some View {
        StudioEditor(vm: vm, state: state, item: StudioRecipe(id: item.id, name: item.name, preset: "", text: item.text), isNote: true)
    }
    private func management(_ page: Tool) -> some View {
        @Bindable var draft = draft
        return Form {
            if !state.result.isEmpty && (page == .bots || page == .notes || page == .flows) {
                Text(l.t("studio." + state.result)).foregroundStyle(palette.muted).font(.footnote)
            }
            switch page {
            case .bots: bots
            case .notes: notes
            case .flows: flows
            case .tasks:
                ForEach(windows) { win in
                    Button { tool = nil; vm.openChat(item.bundle, name: item.name, window: win.id) } label: {
                        HStack { Text(win.title.isEmpty ? item.name : win.title); Spacer(); if item.window == win.id { Image(systemName: "checkmark") } }
                    }
                }
            case .options:
                Section { StudioOptions(state: state, model: $draft.model, skill: $draft.skill) }
                    footer: { Text(l.t("studio.privacy")) }
            default: EmptyView()
            }
        }
        .sheet(item: $recipe) { item in StudioEditor(vm: vm, state: state, item: item, isNote: false) }
        .sheet(item: $note) { item in noteEditor(item) }
        .confirmationDialog(l.t("btn.delete"), isPresented: Binding(get: { !removing.isEmpty }, set: { if !$0 { removing = "" } })) {
            Button(l.t("btn.delete"), role: .destructive) { vm.studioCommand(page == .bots ? "deleteBot" : "deleteNote", ["id": removing]) }
        }
    }
    @ViewBuilder private var bots: some View {
        Section {
            Label(title, systemImage: "macwindow")
            Button(l.t("studio.new") + " Bot") { recipe = StudioRecipe(id: "", name: "", preset: "page") }
        } footer: { Text(l.t("studio.privacy")) }
        ForEach(state.recipes + state.presets) { item in
            let custom = item.preset != item.id
            Section(item.name) {
                if !item.text.isEmpty { Text(item.text).font(.subheadline) }
                HStack {
                    Button(l.t("btn.start")) { vm.sendStudio(self.item, model: model, bot: item.id); tool = nil }
                        .disabled(!available || selected?.run.isEmpty == false || state.busy || !draft.pending.isEmpty)
                    Spacer()
                    Button(l.t("btn.copy")) { recipe = StudioRecipe(id: "", name: item.name, preset: item.preset, text: custom ? item.text : "", model: item.model, skill: item.skill) }
                    if custom {
                        Button(l.t("workspace.edit")) { recipe = item }
                        Button(l.t("btn.delete"), role: .destructive) { removing = item.id }
                    }
                }.buttonStyle(.borderless)
            }
        }
    }
    @ViewBuilder private var notes: some View {
        Button(l.t("studio.new")) { note = StudioNote(id: "", name: "", text: "") }
        ForEach(state.notes) { item in
            Section(item.name) {
                Text(item.text).textSelection(.enabled)
                HStack {
                    Button(l.t("workspace.edit")) { note = item }; Spacer()
                    Button(l.t("btn.delete"), role: .destructive) { removing = item.id }
                }.buttonStyle(.borderless)
            }
        }
    }
    @ViewBuilder private var flows: some View {
        ForEach(plans) { plan in
            Section(name(plan.source) + " → " + name(plan.target)) {
                Text(plan.text + " · " + l.t("studio." + plan.action))
                if plan.approval.isEmpty {
                    Button(l.t("btn.cancel")) { vm.studioCommand("cancel", ["id": plan.id]) }
                } else {
                    Text(plan.evidence).textSelection(.enabled)
                    Button(l.t("studio.approve")) { vm.studioCommand("approve", ["id": plan.approval]) }
                    Button(l.t("studio.reject"), role: .destructive) { vm.studioCommand("reject", ["id": plan.approval]) }
                }
            }
        }
        Section(l.t("studio.hint")) {
            if selected?.run.isEmpty != false { Text(l.t("studio.needTask")) }
            else { Label(title, systemImage: "eye") }
            TextField(l.t("studio.trigger"), text: $trigger)
            Picker(l.t("studio.target"), selection: $target) {
                Text("—").tag("")
                ForEach(state.windows.filter { $0.active && $0.id != source }) { Text($0.name).tag($0.id) }
            }
            Picker(l.t("studio.flows"), selection: $action) {
                Text(l.t("studio.raise")).tag("raise"); Text(l.t("studio.refresh")).tag("refresh")
            }
            Button(l.t("btn.start")) {
                vm.studioCommand("plan", ["pin": source, "run": selected?.run ?? "", "target": target, "text": trigger, "action": action])
            }.disabled(selected?.active != true || selected?.run.isEmpty != false || target.isEmpty || trigger.isEmpty || trigger.count > 80)
        }
    }
}

private struct StudioOptions: View {
    let state: StudioState
    @Binding var model: String
    @Binding var skill: String
    @State private var entering = false
    @State private var other = ""
    private let l = L10nStore.shared
    var body: some View {
        if state.models.isEmpty && !state.customModel { Text(l.t("studio.noModel")).foregroundStyle(.secondary) }
        else {
            Picker(l.t("studio.model"), selection: $model) {
                Text(l.t("studio.default")).tag("")
                if !model.isEmpty && !state.models.contains(model) { Text(model).tag(model) }
                ForEach(state.models, id: \.self) { Text($0).tag($0) }
            }
        }
        if state.customModel {
            Button(l.t("studio.modelID")) { other = ""; entering = true }
                .alert(l.t("studio.modelID"), isPresented: $entering) {
                    TextField("Model ID", text: $other).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button(l.t("btn.done")) { model = other.trimmingCharacters(in: .whitespacesAndNewlines) }.disabled(other.isEmpty)
                    Button(l.t("btn.cancel"), role: .cancel) {}
                }
        }
        Picker(l.t("workspace.skills"), selection: $skill) {
            Text("—").tag("")
            ForEach(state.skills.keys.sorted(), id: \.self) { Text(state.skills[$0] ?? $0).tag($0) }
        }
    }
}

private struct StudioEditor: View {
    let vm: MobileSessionViewModel
    let state: StudioState
    let id: String, isNote: Bool
    @State private var name: String
    @State private var text: String
    @State private var preset: String
    @State private var model: String
    @State private var skill: String
    @Environment(\.dismiss) private var dismiss
    private let l = L10nStore.shared
    init(vm: MobileSessionViewModel, state: StudioState, item: StudioRecipe, isNote: Bool) {
        self.vm = vm; self.state = state; id = item.id; self.isNote = isNote
        _name = State(initialValue: item.name); _text = State(initialValue: item.text)
        _preset = State(initialValue: item.preset); _model = State(initialValue: item.model); _skill = State(initialValue: item.skill)
    }
    var body: some View {
        NavigationStack {
            Form {
                TextField(l.t("studio.name"), text: $name)
                if !isNote {
                    Picker("Bot", selection: $preset) { ForEach(state.presets) { Text($0.name).tag($0.id) } }
                    StudioOptions(state: state, model: $model, skill: $skill)
                }
                TextField(l.t(isNote ? "studio.notes" : "studio.keywords"), text: $text, axis: .vertical).lineLimit(3...16)
                let limit = isNote ? 3000 : 180
                Text("\(text.count) / \(limit)").font(.caption)
                Button(l.t("btn.save")) {
                    vm.studioCommand(isNote ? "saveNote" : "saveBot", ["id": id, "name": name, "text": text, "preset": preset, "model": model, "skill": skill]); dismiss()
                }.disabled((isNote ? text : name).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || text.count > limit || name.count > (isNote ? 80 : 48))
            }.navigationTitle(isNote ? l.t("studio.notes") : "Bot").toolbar { Button(l.t("btn.cancel")) { dismiss() } }
        }
    }
}
