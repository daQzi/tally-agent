import AppKit
import DingPinCore
import SwiftUI

public enum PinPopoverMode: String, Sendable, Equatable, Identifiable {
    case windowAppearance
    case snapshots

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .windowAppearance: return "画面与窗参"
        case .snapshots: return "抓拍记录"
        }
    }

    public var symbol: String {
        switch self {
        case .windowAppearance: return "slider.horizontal.3"
        case .snapshots: return "camera.viewfinder"
        }
    }

    public var preferredHeight: CGFloat {
        switch self {
        case .windowAppearance: return 360
        case .snapshots: return 430
        }
    }
}

struct PinPopoverContainerView: View {
    @Bindable var model: PinPanelHUDModel
    let snapStore: AutoSnapDiskStore

    var onOpacityChanged: (Double) -> Void
    var onKeepRenderingChanged: (Bool) -> Void
    var onBlurMaskChanged: (Bool) -> Void
    var onCursorDodgeChanged: (Bool) -> Void
    var onLocateSource: () -> Void
    var onClearSnapshots: () -> Void
    var onSwitchMode: (PinPopoverMode) -> Void = { _ in }
    var onClose: () -> Void

    private var palette: PrismPalette { ThemeManager.shared.palette }

    var body: some View {
        let activeMode = model.activePopoverMode ?? .windowAppearance

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if let icon = AppIconCache.shared.icon(pid: nil, bundleID: model.bundleID) {
                    Image(nsImage: icon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 22, height: 22)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                } else {
                    PrismBrandMark(size: 20, palette: palette)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(model.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(model.effectiveProfile.displayName)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.62))
                }

                Spacer()

                HStack(spacing: 4) {
                    Image(systemName: activeMode.symbol)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.darkSurfaceHighlight)
                    Text(activeMode.title)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.86))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(Color.white.opacity(0.08), in: Capsule())

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white.opacity(0.8))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.12), in: Circle())
                }
                .buttonStyle(TactilePressButtonStyle())
                .help("关闭弹窗 (Esc)")
            }

            Divider().overlay(Color.white.opacity(0.10))

            switch activeMode {
            case .windowAppearance:
                PinWindowAppearancePopoverView(
                    model: model,
                    onOpacityChanged: onOpacityChanged,
                    onKeepRenderingChanged: onKeepRenderingChanged,
                    onBlurMaskChanged: onBlurMaskChanged,
                    onCursorDodgeChanged: onCursorDodgeChanged,
                    onLocateSource: onLocateSource,
                    onOpenSnapshots: {
                        model.activePopoverMode = .snapshots
                        onSwitchMode(.snapshots)
                    }
                )

            case .snapshots:
                AutoSnapGalleryContentView(
                    pinID: model.pinID,
                    pinTitle: model.title,
                    snapStore: snapStore,
                    onCleared: onClearSnapshots
                )
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(palette.floatingGlassFill)
                )
        }
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(palette.specularRimGradient, lineWidth: 0.9)
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - Popover 1: 浮窗画面与显示参数（顶部栏 ⚙）

private struct PinWindowAppearancePopoverView: View {
    @Bindable var model: PinPanelHUDModel
    let onOpacityChanged: (Double) -> Void
    let onKeepRenderingChanged: (Bool) -> Void
    let onBlurMaskChanged: (Bool) -> Void
    let onCursorDodgeChanged: (Bool) -> Void
    let onLocateSource: () -> Void
    let onOpenSnapshots: () -> Void

    private var palette: PrismPalette { ThemeManager.shared.palette }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 11) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("画面不透明度")
                            .font(.system(size: 11.5, weight: .semibold))
                        Spacer()
                        Text("\(Int((model.opacity * 100).rounded()))%")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { model.opacity },
                            set: { onOpacityChanged($0) }
                        ),
                        in: 0.30...1.0,
                        step: 0.05
                    )
                    Text("仅调节视频画面透明度，外置工具栏与按钮始终保持清晰")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.58))
                }
                .padding(10)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 11, style: .continuous))

                VStack(alignment: .leading, spacing: 8) {
                    Toggle("保持源窗口后台渲染", isOn: Binding(
                        get: { model.keepRendering },
                        set: { onKeepRenderingChanged($0) }
                    ))
                    .font(.system(size: 11.5))

                    Toggle("局部隐私毛玻璃遮罩", isOn: Binding(
                        get: { model.blurMaskEnabled },
                        set: { onBlurMaskChanged($0) }
                    ))
                    .font(.system(size: 11.5))

                    Toggle("鼠标经过画面自动半透避让", isOn: Binding(
                        get: { model.cursorDodgeEnabled },
                        set: { onCursorDodgeChanged($0) }
                    ))
                    .font(.system(size: 11.5))

                    Text("开启后鼠标划过画面时，画面、底部栏与侧边条会同步隐身让路；滑到画面顶边或按住 ⌘ 可唤出操作。")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.56))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 11, style: .continuous))

                HStack(spacing: 6) {
                    Image(systemName: "hand.pinch")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.darkSurfaceHighlight)
                    Text("双指捏合或上下滑可 1.0×~5.0× 局部放大 · 拖拽平移 · 按住 ⌘ 滚轮原窗")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.75))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(9)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                HStack(spacing: 8) {
                    Button("回到原窗口处理", action: onLocateSource)
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)

                    if model.snapshotCount > 0 {
                        Button("抓拍记录 (\(model.snapshotCount))", action: onOpenSnapshots)
                            .controlSize(.small)
                            .buttonStyle(.bordered)
                    }
                    Spacer()
                }
            }
            .padding(.vertical, 2)
        }
    }
}

// MARK: - Popover 3: 抓拍记录

private struct AutoSnapGalleryContentView: View {
    let pinID: UUID
    let pinTitle: String
    let snapStore: AutoSnapDiskStore
    let onCleared: () -> Void

    @State private var entries: [AutoSnapEntry] = []
    @State private var copiedEntryID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(pinTitle) · 异常与 AI 抓拍记录")
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                if !entries.isEmpty {
                    Button("清空") {
                        snapStore.clearSnapshots(for: pinID)
                        entries = []
                        onCleared()
                    }
                    .controlSize(.small)
                }
            }

            if entries.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "photo.stack")
                        .font(.system(size: 26))
                        .foregroundStyle(.secondary)
                    Text("暂无抓拍记录")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(entries) { entry in
                            AutoSnapCard(
                                entry: entry,
                                imageURL: snapStore.imageURL(for: entry),
                                isCopied: copiedEntryID == entry.id,
                                onCopyOCR: {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(entry.ocrExcerpt, forType: .string)
                                    copiedEntryID = entry.id
                                }
                            )
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .onAppear {
            entries = snapStore.snapshots(for: pinID)
        }
    }
}

private struct AutoSnapCard: View {
    let entry: AutoSnapEntry
    let imageURL: URL
    let isCopied: Bool
    let onCopyOCR: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Circle()
                    .fill(severityColor)
                    .frame(width: 7, height: 7)
                Text(entry.headline)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                Text(entry.capturedAt, style: .time)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            if let image = NSImage(contentsOf: imageURL) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxHeight: 130)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if !entry.ocrExcerpt.isEmpty {
                Text(entry.ocrExcerpt)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .textSelection(.enabled)
            }

            HStack {
                Spacer()
                Button(isCopied ? "已复制" : "复制识别文字") {
                    onCopyOCR()
                }
                .controlSize(.mini)
                .buttonStyle(.bordered)
            }
        }
        .padding(9)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var severityColor: Color {
        switch entry.severity {
        case .critical: return .red
        case .warning: return .orange
        case .success: return .green
        case .info: return .blue
        }
    }
}
