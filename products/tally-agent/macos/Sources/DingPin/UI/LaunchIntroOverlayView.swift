import TallySharedUI
import AppKit
import DingPinCore
import SwiftUI

public struct LaunchIntroOverlayView: View {
    public let style: LaunchIntroStyle
    public var onFinished: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var cameraProgress: CGFloat = 0
    @State private var overlayOpacity = 1.0
    @State private var didFinish = false
    @State private var escMonitor: Any?

    private var staticScene: Bool { reduceMotion || ThemeManager.shouldReduceMotion }

    public init(style: LaunchIntroStyle, onFinished: @escaping () -> Void) {
        self.style = style
        self.onFinished = onFinished
    }

    public var body: some View {
        let isDark = colorScheme == .dark
        let paper = isDark ? BrushedReelTokens.dark : BrushedReelTokens.light
        GeometryReader { geometry in
            ZStack {
                paper.plateMid
                BrushedReelBackdrop(isDark: isDark)
                if style == .matrix {
                    Canvas { context, size in
                        for x in stride(from: CGFloat(16), to: size.width, by: 22) {
                            for y in stride(from: size.height * 0.75, to: size.height, by: 22) {
                                context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1, height: 1)), with: .color(paper.ink.opacity(0.10)))
                            }
                        }
                    }
                    .accessibilityHidden(true)
                }

                LaunchCameraScene(progress: staticScene ? 1 : cameraProgress,
                                  tagline: L10n.tr("app.tagline", default: "给重要窗口，装一盏哨灯。"))
                    .padding(.top, geometry.safeAreaInsets.top)
                    .padding(.bottom, max(geometry.safeAreaInsets.bottom, 24) + BrushedReelTokens.touchSize)

                VStack {
                    Spacer()
                    Button(action: completeImmediately) {
                        Text(L10n.tr("intro.skip_desktop", default: "Click anywhere or press Esc to skip"))
                            .font(.system(size: 13))
                            .foregroundStyle(paper.ink)
                            .multilineTextAlignment(.center)
                            .frame(minHeight: BrushedReelTokens.touchSize)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, BrushedReelTokens.pageMargin)
                    .padding(.bottom, max(geometry.safeAreaInsets.bottom, 24))
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
        .ignoresSafeArea()
        .opacity(overlayOpacity)
        .contentShape(Rectangle())
        .onTapGesture { completeImmediately() }
        .task {
            installEscMonitor()
            await runIntroSequence()
        }
        .onDisappear { removeEscMonitor() }
    }

    private func runIntroSequence() async {
        if !staticScene {
            withAnimation(.linear(duration: LaunchCamera.duration)) { cameraProgress = 1 }
        }
        do {
            try await Task.sleep(for: .milliseconds(staticScene ? 450 : BrushedReelTokens.launchMs - BrushedReelTokens.launchFadeMs))
            guard !didFinish else { return }
            if !staticScene {
                withAnimation(.easeOut(duration: Double(BrushedReelTokens.launchFadeMs) / 1000)) { overlayOpacity = 0 }
            }
            try await Task.sleep(for: .milliseconds(BrushedReelTokens.launchFadeMs))
            completeImmediately()
        } catch { }
    }

    private func completeImmediately() {
        guard !didFinish else { return }
        didFinish = true
        removeEscMonitor()
        onFinished()
    }

    private func installEscMonitor() {
        guard escMonitor == nil else { return }
        escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53 else { return event }
            DispatchQueue.main.async { completeImmediately() }
            return nil
        }
    }

    private func removeEscMonitor() {
        if let escMonitor {
            NSEvent.removeMonitor(escMonitor)
            self.escMonitor = nil
        }
    }
}
