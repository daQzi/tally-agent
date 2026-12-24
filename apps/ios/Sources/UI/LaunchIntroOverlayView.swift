import SwiftUI

public struct LaunchIntroOverlayView: View {
    public var onFinished: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    private let l10n = L10nStore.shared

    @State private var cameraProgress: CGFloat = 0
    @State private var overlayOpacity = 1.0
    @State private var didComplete = false

    public init(onFinished: @escaping () -> Void) {
        self.onFinished = onFinished
    }

    public var body: some View {
        let isDark = colorScheme == .dark
        let paper = isDark ? BrushedReelTokens.dark : BrushedReelTokens.light
        GeometryReader { geometry in
            ZStack {
                paper.plateMid
                BrushedReelBackdrop(isDark: isDark)
                LaunchCameraScene(progress: reduceMotion ? 1 : cameraProgress,
                                  tagline: l10n.t("app.tagline"))
                    .padding(.top, geometry.safeAreaInsets.top)
                    .padding(.bottom, max(geometry.safeAreaInsets.bottom, 24) + BrushedReelTokens.touchSize)

                VStack {
                    Spacer()
                    Button(action: completeOnce) {
                        Text(l10n.t("intro.skip_mobile"))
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
        .onTapGesture { completeOnce() }
        .task(id: scenePhase) {
            guard scenePhase == .active, !didComplete else { return }
            overlayOpacity = 1
            if !reduceMotion {
                withAnimation(.linear(duration: LaunchCamera.duration)) { cameraProgress = 1 }
            }
            do {
                try await Task.sleep(for: .milliseconds(reduceMotion ? 450 : BrushedReelTokens.launchMs - BrushedReelTokens.launchFadeMs))
                guard !didComplete else { return }
                if !reduceMotion {
                    withAnimation(.easeOut(duration: Double(BrushedReelTokens.launchFadeMs) / 1000)) { overlayOpacity = 0 }
                }
                try await Task.sleep(for: .milliseconds(BrushedReelTokens.launchFadeMs))
                completeOnce()
            } catch { }
        }
    }

    private func completeOnce() {
        guard !didComplete else { return }
        didComplete = true
        onFinished()
    }
}
