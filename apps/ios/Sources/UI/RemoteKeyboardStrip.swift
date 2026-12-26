import SwiftUI
import UIKit

/// UIKit-backed direct IME / Dictation text field porting OpenUU v0.13.0 (`99d4a9c7`):
/// overrides `unmarkText()` and `insertDictationResult(_:)` with incremental prefix tracking
/// so active iOS streaming Dictation and third-party voice keyboards never drop or restart mid-sentence.
private struct DirectDictationTextField: UIViewRepresentable {
    let placeholder: String
    @Binding var text: String
    let isFocused: Bool
    let isSecure: Bool
    let textColor: UIColor
    let placeholderColor: UIColor
    let onCommitDirect: (String) -> Void
    let onSubmit: () -> Void
    let onFocusChanged: (Bool) -> Void

    func makeUIView(context: Context) -> DictationAwareUITextField {
        let tf = DictationAwareUITextField()
        tf.font = .systemFont(ofSize: 13.5)
        tf.textColor = textColor
        tf.returnKeyType = .send
        tf.autocorrectionType = isSecure ? .no : .default
        tf.spellCheckingType = isSecure ? .no : .default
        tf.smartQuotesType = isSecure ? .no : .default
        tf.smartDashesType = isSecure ? .no : .default
        tf.isSecureTextEntry = isSecure
        tf.autocapitalizationType = .none
        tf.clearButtonMode = .whileEditing
        tf.attributedPlaceholder = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: placeholderColor]
        )
        tf.onTextChanged = { newText in
            if text != newText {
                text = newText
            }
        }
        tf.onDictationChunk = { chunk in
            onCommitDirect(chunk)
        }
        tf.onSubmitPressed = onSubmit
        tf.onFocusChanged = onFocusChanged
        return tf
    }

    func updateUIView(_ uiView: DictationAwareUITextField, context: Context) {
        uiView.textColor = textColor
        uiView.autocorrectionType = isSecure ? .no : .default
        uiView.spellCheckingType = isSecure ? .no : .default
        uiView.smartQuotesType = isSecure ? .no : .default
        uiView.smartDashesType = isSecure ? .no : .default
        if uiView.isSecureTextEntry != isSecure {
            uiView.isSecureTextEntry = isSecure
        }
        uiView.attributedPlaceholder = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: placeholderColor]
        )
        if !uiView.isDictatingNow() && uiView.markedTextRange == nil && uiView.text != text {
            uiView.syncExternalText(text)
        }
        if isFocused && !uiView.isFirstResponder {
            DispatchQueue.main.async {
                if !uiView.isFirstResponder {
                    uiView.becomeFirstResponder()
                }
            }
        } else if !isFocused && uiView.isFirstResponder {
            uiView.resignFirstResponder()
        }
    }
}

private final class DictationAwareUITextField: UITextField, UITextFieldDelegate {
    var onTextChanged: ((String) -> Void)?
    var onDictationChunk: ((String) -> Void)?
    var onSubmitPressed: (() -> Void)?
    var onFocusChanged: ((Bool) -> Void)?

    private var internalMutation = false
    private var committedPrefixLength = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        addTarget(self, action: #selector(handleEditingChanged), for: .editingChanged)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleInputModeDidChange),
            name: UITextInputMode.currentInputModeDidChangeNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func isDictatingNow() -> Bool {
        textInputMode?.primaryLanguage == "dictation"
    }

    func syncExternalText(_ value: String) {
        internalMutation = true
        defer { internalMutation = false }
        text = value
        committedPrefixLength = 0
    }

    override func unmarkText() {
        super.unmarkText()
        // UIKit may finalize dictation via `unmarkText()` without firing `.editingChanged`.
        if !internalMutation {
            onTextChanged?(text ?? "")
        }
    }

    override func insertDictationResult(_ dictationResult: [UIDictationPhrase]) {
        let phrase = dictationResult.map(\.text).joined()
        if !phrase.isEmpty {
            let existing = text ?? ""
            let updated = existing + phrase
            internalMutation = true
            text = updated
            internalMutation = false
            onTextChanged?(updated)
            return
        }
        super.insertDictationResult(dictationResult)
        onTextChanged?(text ?? "")
    }

    @objc private func handleInputModeDidChange() {
        if !isDictatingNow(), markedTextRange == nil {
            onTextChanged?(text ?? "")
        }
    }

    @objc private func handleEditingChanged() {
        guard !internalMutation else { return }
        onTextChanged?(text ?? "")
    }

    func textFieldDidBeginEditing(_ textField: UITextField) {
        onFocusChanged?(true)
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        onTextChanged?(text ?? "")
        onFocusChanged?(false)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        onSubmitPressed?()
        return false
    }
}

/// Compact Precision Utility keyboard + built-in Voice Dictation accessory bar for iOS Remote Workspace.
public struct RemoteKeyboardStrip: View {
    @Bindable public var viewModel: MobileSessionViewModel
    @Binding public var imeDraft: String
    public let palette: DingPinMobilePalette
    public var autoFocusInput: Bool = false
    public var focusRequestSeq: Int = 0
    public var isSecureField: Bool = false
    public var showRefocusInput: Bool = false
    public var onRefocusInput: () -> Void = {}
    public var onDismiss: () -> Void

    @State private var showImeBox: Bool = true
    @State private var showMoreShortcuts: Bool = false
    @State private var isImeFieldFocused: Bool = false
    @State private var voiceHoldMode: Bool = false
    @State private var voiceCancelZone: Bool = false
    @State private var voiceEngine = MobileVoiceInputEngine()
    @State private var voiceBaseDraft: String = ""
    private let l10n = L10nStore.shared

    public init(
        viewModel: MobileSessionViewModel,
        imeDraft: Binding<String>,
        palette: DingPinMobilePalette,
        autoFocusInput: Bool = false,
        focusRequestSeq: Int = 0,
        isSecureField: Bool = false,
        showRefocusInput: Bool = false,
        onRefocusInput: @escaping () -> Void = {},
        onDismiss: @escaping () -> Void
    ) {
        self.viewModel = viewModel
        self._imeDraft = imeDraft
        self.palette = palette
        self.autoFocusInput = autoFocusInput
        self.focusRequestSeq = focusRequestSeq
        self.isSecureField = isSecureField
        self.showRefocusInput = showRefocusInput
        self.onRefocusInput = onRefocusInput
        self.onDismiss = onDismiss
    }

    public var body: some View {
        VStack(spacing: 4) {
            if let err = voiceEngine.errorText, !err.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.vermilion)
                    Text(err)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.ink)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    if voiceEngine.permissionDenied, let url = URL(string: UIApplication.openSettingsURLString) {
                        Button(l10n.t("mobile.open_settings")) {
                            UIApplication.shared.open(url)
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(palette.azure)
                    }
                    Button {
                        voiceEngine.errorText = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(palette.muted)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(palette.vermilionSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .padding(.horizontal, 8)
            }

            if showImeBox {
                if !isSecureField {
                    WeChatVoiceRecordingHud(
                        isRecording: voiceEngine.isRecording,
                        isCancelZone: voiceCancelZone,
                        audioLevel: voiceEngine.audioLevel,
                        partialText: voiceEngine.latestTranscript,
                        palette: palette
                    )
                    .padding(.horizontal, 8)
                }
                if isSecureField {
                    HStack(spacing: 5) {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(palette.muted)
                        Text("密码安全输入 · 已关闭联想与听写")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.muted)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                }
                HStack(spacing: 6) {
                    if !isSecureField {
                        // WeChat-style toggle between Keyboard Input & Hold-to-Talk Bar
                        Button {
                            if voiceEngine.isRecording {
                                voiceEngine.cancel()
                            }
                            voiceHoldMode.toggle()
                            isImeFieldFocused = !voiceHoldMode
                        } label: {
                            Image(systemName: voiceHoldMode ? "keyboard" : "mic.fill")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(voiceHoldMode ? palette.azure : palette.ink)
                                .frame(width: 32, height: 32)
                                .background(
                                    voiceHoldMode ? palette.azureSoft : palette.recessed,
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                    }

                    if !isSecureField && voiceHoldMode {
                        WeChatHoldToTalkButton(
                            isRecording: voiceEngine.isRecording,
                            isCancelZone: $voiceCancelZone,
                            height: 32,
                            palette: palette,
                            onStartRecording: {
                                voiceBaseDraft = imeDraft
                                voiceEngine.start { text, isFinal in
                                    let prefix = voiceBaseDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                                    imeDraft = prefix.isEmpty ? text : "\(prefix) \(text)"
                                    if isFinal && !text.isEmpty {
                                        voiceHoldMode = false
                                    }
                                }
                            },
                            onFinishRecording: {
                                voiceEngine.stopGracefully()
                            },
                            onCancelRecording: {
                                voiceEngine.cancel()
                                imeDraft = voiceBaseDraft
                            }
                        )
                    } else {
                        DirectDictationTextField(
                            placeholder: isSecureField
                                ? "输入密码后点击发送…"
                                : l10n.t("ws.ime_placeholder"),
                            text: $imeDraft,
                            isFocused: isImeFieldFocused,
                            isSecure: isSecureField,
                            textColor: UIColor(palette.ink),
                            placeholderColor: UIColor(palette.muted),
                            onCommitDirect: { chunk in
                                viewModel.commitImeText(chunk)
                            },
                            onSubmit: {
                                submitDraftOrReturn()
                            },
                            onFocusChanged: { focused in
                                isImeFieldFocused = focused
                            }
                        )
                        .frame(height: 32)
                        .padding(.horizontal, 8)
                        .background(palette.recessed, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }

                    let isEmptyDraft = imeDraft.isEmpty
                    let isCompactReturn = isEmptyDraft && !isSecureField && voiceHoldMode
                    Button {
                        submitDraftOrReturn()
                    } label: {
                        Text(isEmptyDraft ? "↩" : l10n.t("btn.send"))
                            .font(.system(size: isEmptyDraft ? 13 : 12, weight: .semibold))
                            .foregroundStyle(isCompactReturn ? palette.ink : palette.ctaInk)
                            .padding(.horizontal, isEmptyDraft ? 0 : 12)
                            .frame(width: isEmptyDraft ? 32 : nil, height: 32)
                            .background(
                                isCompactReturn ? palette.recessed : palette.ctaStart,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(isCompactReturn ? palette.border : .clear, lineWidth: isCompactReturn ? 0.75 : 0)
                            )
                    }
                    .buttonStyle(.plain)
                    .animation(.spring(response: 0.25, dampingFraction: 0.8), value: isEmptyDraft)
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
                        keyCap("ABC", active: showImeBox) {
                            showImeBox.toggle()
                            if showImeBox { isImeFieldFocused = true }
                        }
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

                Button(l10n.t("remote.kb.dismiss")) {
                    voiceEngine.cancel()
                    isImeFieldFocused = false
                    onDismiss()
                }
                .font(.caption2.bold())
                .foregroundStyle(palette.ink)
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background(palette.recessed, in: Capsule())
                .buttonStyle(.plain)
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
        .padding(.vertical, 5)
        .background(palette.surface.opacity(0.98))
        .overlay(alignment: .top) {
            Rectangle().fill(palette.border).frame(height: 0.5)
        }
        .onDisappear {
            voiceEngine.cancel()
        }
        .task(id: "\(autoFocusInput)-\(focusRequestSeq)-\(viewModel.touchFeedback?.timestampMs ?? 0)") {
            guard autoFocusInput else { return }
            showImeBox = true
            try? await Task.sleep(for: .milliseconds(70))
            guard !Task.isCancelled, showImeBox else { return }
            isImeFieldFocused = true
        }
    }

    private func toggleVoiceCapture() {
        if voiceEngine.isRecording {
            voiceEngine.stopGracefully()
        } else {
            showImeBox = true
            isImeFieldFocused = false
            voiceBaseDraft = imeDraft
            voiceEngine.start { text, _ in
                let prefix = voiceBaseDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                imeDraft = prefix.isEmpty ? text : "\(prefix) \(text)"
            }
        }
    }

    private func submitDraftOrReturn() {
        if voiceEngine.isRecording {
            voiceEngine.stopGracefully()
        }
        let text = imeDraft
        if !text.isEmpty {
            viewModel.commitImeText(text)
            imeDraft = ""
            voiceBaseDraft = ""
        } else {
            viewModel.sendKeyTap(keyCode: MacKeyCodes.return)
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
