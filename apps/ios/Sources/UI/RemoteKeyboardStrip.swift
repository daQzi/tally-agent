import SwiftUI

/// Compact 34pt single-row keyboard accessory bar docked cleanly above input.
public struct RemoteKeyboardStrip: View {
    @Bindable public var viewModel: MobileSessionViewModel
    @Binding public var imeDraft: String
    public let palette: DingPinMobilePalette
    public var autoFocusInput: Bool = false
    public var showRefocusInput: Bool = false
    public var onRefocusInput: () -> Void = {}
    public var onDismiss: () -> Void

    @State private var showImeBox: Bool = false
    @State private var showMoreShortcuts: Bool = false
    @FocusState private var isImeFieldFocused: Bool
    private let l10n = L10nStore.shared

    public init(
        viewModel: MobileSessionViewModel,
        imeDraft: Binding<String>,
        palette: DingPinMobilePalette,
        autoFocusInput: Bool = false,
        showRefocusInput: Bool = false,
        onRefocusInput: @escaping () -> Void = {},
        onDismiss: @escaping () -> Void
    ) {
        self.viewModel = viewModel
        self._imeDraft = imeDraft
        self.palette = palette
        self.autoFocusInput = autoFocusInput
        self.showRefocusInput = showRefocusInput
        self.onRefocusInput = onRefocusInput
        self.onDismiss = onDismiss
    }

    public var body: some View {
        VStack(spacing: 4) {
            if showImeBox {
                HStack(spacing: 6) {
                    TextField(l10n.t("ws.ime_placeholder"), text: $imeDraft)
                        .focused($isImeFieldFocused)
                        .font(.caption)
                        .foregroundStyle(palette.ink)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(palette.recessed, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    Button(l10n.t("btn.send")) {
                        if !imeDraft.isEmpty {
                            viewModel.commitImeText(imeDraft)
                            imeDraft = ""
                        } else {
                            viewModel.sendKeyTap(keyCode: MacKeyCodes.return)
                        }
                    }
                    .font(.caption2.bold())
                    .foregroundStyle(palette.azure)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(palette.azureSoft, in: Capsule())
                }
                .padding(.horizontal, 8)
            }

            HStack(spacing: 5) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        if showRefocusInput {
                            Button(action: onRefocusInput) {
                                Label(l10n.t("ws.ime_focus_input"), systemImage: "arrow.down.to.line")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(palette.azure)
                                    .padding(.horizontal, 8)
                                    .frame(height: 26)
                                    .background(palette.azureSoft, in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                        keyCap("ABC") { showImeBox.toggle() }
                        keyCap("Esc") { viewModel.sendKeyTap(keyCode: MacKeyCodes.escape) }
                        keyCap("Tab") { viewModel.sendKeyTap(keyCode: MacKeyCodes.tab) }
                        keyCap("⌘", active: (viewModel.stickyModifiers & MacModifiers.command) != 0) {
                            viewModel.toggleStickyModifier(MacModifiers.command)
                        }
                        keyCap("⌃", active: (viewModel.stickyModifiers & MacModifiers.control) != 0) {
                            viewModel.toggleStickyModifier(MacModifiers.control)
                        }
                        keyCap("⌥", active: (viewModel.stickyModifiers & MacModifiers.option) != 0) {
                            viewModel.toggleStickyModifier(MacModifiers.option)
                        }
                        keyCap("⇧", active: (viewModel.stickyModifiers & MacModifiers.shift) != 0) {
                            viewModel.toggleStickyModifier(MacModifiers.shift)
                        }
                        keyCap("⌫") { viewModel.sendKeyTap(keyCode: MacKeyCodes.delete) }
                        keyCap("↩") { viewModel.sendKeyTap(keyCode: MacKeyCodes.return) }
                        keyCap("y↩") { viewModel.sendQuickCommand("y") }
                        keyCap("n↩") { viewModel.sendQuickCommand("n") }
                        keyCap("⌃C") { viewModel.sendKeyTap(keyCode: MacKeyCodes.c, modifiers: MacModifiers.control) }
                        keyCap("←") { viewModel.sendKeyTap(keyCode: MacKeyCodes.left) }
                        keyCap("↓") { viewModel.sendKeyTap(keyCode: MacKeyCodes.down) }
                        keyCap("↑") { viewModel.sendKeyTap(keyCode: MacKeyCodes.up) }
                        keyCap("→") { viewModel.sendKeyTap(keyCode: MacKeyCodes.right) }
                        keyCap(l10n.t("ws.kb_more_keys"), active: showMoreShortcuts) {
                            showMoreShortcuts.toggle()
                        }
                    }
                }

                Button(l10n.t("remote.kb.dismiss"), action: onDismiss)
                    .font(.caption2.bold())
                    .foregroundStyle(palette.ink)
                    .padding(.horizontal, 9)
                    .frame(height: 28)
                    .background(palette.recessed, in: Capsule())
            }
            .frame(height: 34)
            .padding(.horizontal, 8)

            if showMoreShortcuts {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        keyCap("⌘C") { viewModel.sendKeyTap(keyCode: MacKeyCodes.c, modifiers: MacModifiers.command) }
                        keyCap("⌘V") { viewModel.sendKeyTap(keyCode: MacKeyCodes.v, modifiers: MacModifiers.command) }
                        keyCap("⌘X") { viewModel.sendKeyTap(keyCode: MacKeyCodes.x, modifiers: MacModifiers.command) }
                        keyCap("⌘Z") { viewModel.sendKeyTap(keyCode: MacKeyCodes.z, modifiers: MacModifiers.command) }
                        keyCap("⌘A") { viewModel.sendKeyTap(keyCode: MacKeyCodes.a, modifiers: MacModifiers.command) }
                        keyCap("⌘S") { viewModel.sendKeyTap(keyCode: MacKeyCodes.s, modifiers: MacModifiers.command) }
                        keyCap("⌘Space") { viewModel.sendKeyTap(keyCode: MacKeyCodes.space, modifiers: MacModifiers.command) }
                        keyCap("⌘Tab") { viewModel.sendKeyTap(keyCode: MacKeyCodes.tab, modifiers: MacModifiers.command) }
                        keyCap("Home") { viewModel.sendKeyTap(keyCode: MacKeyCodes.home) }
                        keyCap("End") { viewModel.sendKeyTap(keyCode: MacKeyCodes.end) }
                        keyCap("PgUp") { viewModel.sendKeyTap(keyCode: MacKeyCodes.pageUp) }
                        keyCap("PgDn") { viewModel.sendKeyTap(keyCode: MacKeyCodes.pageDown) }
                    }
                }
                .frame(height: 30)
                .padding(.horizontal, 8)
            }
        }
        .padding(.vertical, 4)
        .background(palette.surface.opacity(0.98))
        .task(id: autoFocusInput ? (viewModel.touchFeedback?.timestampMs ?? 0) : nil) {
            guard autoFocusInput else { return }
            showImeBox = true
            // The strip can remain mounted after the system keyboard is dismissed.
            // Each new field tap must be able to request focus again.
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled, showImeBox else { return }
            isImeFieldFocused = true
        }
    }

    private func keyCap(_ title: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(active ? palette.azure : palette.ink)
                .padding(.horizontal, 9)
                .frame(height: 26)
                .background(active ? palette.azureSoft : palette.recessed, in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
