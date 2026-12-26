import SwiftUI
import UIKit

/// Native Remote Terminal (PTY / ConPTY) view on iOS with quick control-key accessory strip,
/// voice dictation input, ANSI normalization, and automatic scroll-to-bottom.
public struct RemoteTerminalView: View {
    public var viewModel: MobileSessionViewModel
    public let initialCwd: String?
    public let onClose: () -> Void

    private let l10n = L10nStore.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var commandText: String = ""
    @State private var voiceBaseText: String = ""
    @State private var voiceHoldMode: Bool = false
    @State private var voiceCancelZone: Bool = false
    @State private var voiceEngine = MobileVoiceInputEngine()
    @FocusState private var inputFocused: Bool

    public init(viewModel: MobileSessionViewModel, initialCwd: String? = nil, onClose: @escaping () -> Void) {
        self.viewModel = viewModel
        self.initialCwd = initialCwd
        self.onClose = onClose
    }

    public var body: some View {
        let palette = DingPinMobilePalette.palette(for: colorScheme)
        NavigationStack {
            VStack(spacing: 0) {
                statusHeader(palette: palette)

                if let err = viewModel.remoteTermError, !err.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.vermilion)
                        Text(err)
                            .font(.system(size: 12.5))
                            .foregroundStyle(palette.vermilion)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button(l10n.t("mobile.term.reconnect")) {
                            viewModel.openRemoteTerminal(cwd: initialCwd)
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.azure)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(palette.vermilionSoft)
                }

                // Terminal scrollback buffer
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(viewModel.remoteTermOutput.isEmpty
                                 ? (viewModel.remoteTermConnecting ? l10n.t("mobile.term.connecting") : "$ ")
                                 : viewModel.remoteTermOutput)
                                .font(.system(size: 12.5, design: .monospaced))
                                .foregroundStyle(Color(red: 0.90, green: 0.92, blue: 0.94))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                            Color.clear
                                .frame(height: 1)
                                .id("term-bottom")
                        }
                    }
                    .background(Color(red: 0.055, green: 0.062, blue: 0.075))
                    .onChange(of: viewModel.remoteTermOutput.count) { _, _ in
                        withAnimation(.easeOut(duration: 0.12)) {
                            proxy.scrollTo("term-bottom", anchor: .bottom)
                        }
                    }
                }

                WeChatVoiceRecordingHud(
                    isRecording: voiceEngine.isRecording,
                    isCancelZone: voiceCancelZone,
                    audioLevel: voiceEngine.audioLevel,
                    partialText: voiceEngine.latestTranscript,
                    palette: palette
                )
                .padding(.horizontal, 12)
                .padding(.vertical, 6)

                if !voiceEngine.isRecording, let voiceErr = voiceEngine.errorText, !voiceErr.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.vermilion)
                        Text(voiceErr)
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        if voiceEngine.permissionDenied, let settingsUrl = URL(string: UIApplication.openSettingsURLString) {
                            Button("去设置") {
                                UIApplication.shared.open(settingsUrl)
                            }
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(palette.azure)
                        }
                        Button {
                            voiceEngine.errorText = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(palette.muted)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(palette.vermilionSoft)
                }

                // Quick accessory keys (Ctrl+C, Tab, Esc, arrows, pipes)
                quickKeyStrip(palette: palette)

                // Command input bar + Voice Mic + Send
                inputBar(palette: palette)
            }
            .background(palette.canvas.ignoresSafeArea())
            .navigationTitle(l10n.t("mobile.remote.terminal"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(l10n.t("btn.close")) {
                        voiceEngine.stopGracefully()
                        viewModel.closeRemoteTerminal()
                        onClose()
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button(l10n.t("mobile.term.clear")) {
                        viewModel.clearRemoteTerminalOutput()
                    }
                    .font(.system(size: 13))
                    Button {
                        viewModel.openRemoteTerminal(cwd: initialCwd)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .onAppear {
                if !viewModel.remoteTermConnected && !viewModel.remoteTermConnecting {
                    viewModel.openRemoteTerminal(cwd: initialCwd)
                }
            }
            .onDisappear {
                voiceEngine.stopGracefully()
            }
        }
    }

    private func statusHeader(palette: DingPinMobilePalette) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(viewModel.remoteTermConnected ? palette.emerald : (viewModel.remoteTermConnecting ? palette.azure : palette.vermilion))
                .frame(width: 7, height: 7)
            Text(viewModel.remoteTermConnected
                 ? l10n.t("mobile.term.connected")
                 : (viewModel.remoteTermConnecting ? l10n.t("mobile.term.connecting") : l10n.t("mobile.term.closed")))
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(palette.ink)
            if !viewModel.remoteTermCwd.isEmpty {
                Text(viewModel.remoteTermCwd)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(palette.muted)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(palette.surface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.border).frame(height: 0.5)
        }
    }

    private func quickKeyStrip(palette: DingPinMobilePalette) -> some View {
        let keys: [(String, Data)] = [
            ("Ctrl+C", Data([0x03])),
            ("Tab", Data([0x09])),
            ("Esc", Data([0x1B])),
            ("↑", Data([0x1B, 0x5B, 0x41])),
            ("↓", Data([0x1B, 0x5B, 0x42])),
            ("|", Data("|".utf8)),
            ("/", Data("/".utf8)),
            ("~", Data("~".utf8)),
            ("Ctrl+D", Data([0x04]))
        ]
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(keys, id: \.0) { label, bytes in
                    Button {
                        viewModel.sendRemoteTerminalRawBytes(bytes)
                    } label: {
                        Text(label)
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(label == "Ctrl+C" ? palette.vermilion : palette.ink)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(palette.canvas, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(palette.surface)
        .overlay(alignment: .top) { Rectangle().fill(palette.border).frame(height: 0.5) }
    }

    private func inputBar(palette: DingPinMobilePalette) -> some View {
        HStack(spacing: 8) {
            Button {
                if voiceEngine.isRecording {
                    voiceEngine.cancel()
                }
                voiceHoldMode.toggle()
                inputFocused = !voiceHoldMode
            } label: {
                Image(systemName: voiceHoldMode ? "keyboard" : "mic.fill")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(voiceHoldMode ? palette.azure : palette.ink)
                    .frame(width: 36, height: 36)
                    .background(voiceHoldMode ? palette.azureSoft : palette.canvas, in: Circle())
            }
            .buttonStyle(.plain)

            if voiceHoldMode {
                WeChatHoldToTalkButton(
                    isRecording: voiceEngine.isRecording,
                    isCancelZone: $voiceCancelZone,
                    height: 36,
                    palette: palette,
                    onStartRecording: {
                        voiceBaseText = commandText
                        voiceEngine.start { recognized, isFinal in
                            let prefix = voiceBaseText.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !recognized.isEmpty {
                                commandText = prefix.isEmpty ? recognized : "\(prefix) \(recognized)"
                            }
                            if isFinal && !recognized.isEmpty {
                                voiceHoldMode = false
                            }
                        }
                    },
                    onFinishRecording: {
                        voiceEngine.stopGracefully()
                    },
                    onCancelRecording: {
                        voiceEngine.cancel()
                        commandText = voiceBaseText
                    }
                )
            } else {
                TextField(l10n.t("mobile.term.input_placeholder"), text: $commandText)
                    .font(.system(size: 14, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.send)
                    .focused($inputFocused)
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .background(palette.canvas, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .onSubmit { sendCurrentLine() }
            }

            let compactSend = voiceHoldMode && commandText.isEmpty
            Button {
                sendCurrentLine()
            } label: {
                HStack(spacing: compactSend ? 0 : 4) {
                    Image(systemName: "paperplane.fill")
                        .font(.system(size: compactSend ? 14 : 12.5, weight: .semibold))
                    if !compactSend {
                        Text(l10n.t("mobile.term.send"))
                            .font(.system(size: 13.5, weight: .semibold))
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(
                    compactSend
                        ? (viewModel.remoteTermConnected ? palette.ink : palette.muted)
                        : .white
                )
                .padding(.horizontal, compactSend ? 0 : 14)
                .frame(width: compactSend ? 36 : nil, height: 36)
                .background(
                    !viewModel.remoteTermConnected
                        ? palette.muted.opacity(0.32)
                        : (compactSend ? palette.canvas : palette.azure),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(compactSend ? palette.border : .clear, lineWidth: compactSend ? 0.75 : 0)
                )
            }
            .buttonStyle(.plain)
            .disabled(!viewModel.remoteTermConnected)
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: compactSend)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(palette.surface)
        .overlay(alignment: .top) { Rectangle().fill(palette.border).frame(height: 0.5) }
    }

    private func sendCurrentLine() {
        guard viewModel.remoteTermConnected else { return }
        if voiceEngine.isRecording {
            voiceEngine.stopGracefully()
        }
        let line = commandText
        commandText = ""
        viewModel.sendRemoteTerminalInput(line + "\n")
    }
}
