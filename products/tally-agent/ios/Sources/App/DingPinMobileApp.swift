import SwiftUI
import UIKit
import Darwin
import UserNotifications

struct WatchNotificationTarget: Sendable, Equatable {
    let deviceID: String
    let pinID: String
    let alertID: String
}

public final class AppOrientationDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate, ObservableObject {
    @MainActor @Published var watchTarget: WatchNotificationTarget?

    public func application(_ application: UIApplication,
                            didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    nonisolated public func userNotificationCenter(_ center: UNUserNotificationCenter,
                                                   willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated public func userNotificationCenter(_ center: UNUserNotificationCenter,
                                                   didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let deviceID = info["deviceID"] as? String, !deviceID.isEmpty,
              let pinID = info["pinID"] as? String, !pinID.isEmpty,
              let alertID = info["alertID"] as? String, !alertID.isEmpty else { return }
        await MainActor.run { watchTarget = WatchNotificationTarget(deviceID: deviceID, pinID: pinID, alertID: alertID) }
    }

    @MainActor public static var orientationLock: UIInterfaceOrientationMask = .allButUpsideDown

    public func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        MainActor.assumeIsolated {
            Self.orientationLock
        }
    }
}

@MainActor
public enum OrientationController {
    public static func setPreferred(landscape: Bool?) {
        let mask: UIInterfaceOrientationMask
        switch landscape {
        case .some(true):
            mask = .landscape
        case .some(false):
            mask = .portrait
        case .none:
            mask = .allButUpsideDown
        }
        AppOrientationDelegate.orientationLock = mask
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            windowScene.windows.forEach { window in
                window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
            if landscape != nil {
                windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
            }
        }
    }
}

@main
public struct DingPinMobileApp: App {
    @UIApplicationDelegateAdaptor(AppOrientationDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var viewModel = MobileSessionViewModel()
    @Environment(\.openURL) private var openURL
    @State private var updateLinkFailed = false
    private let l10n = L10nStore.shared

    public init() {}

    public var body: some Scene {
        WindowGroup {
            ZStack {
                if viewModel.canUseApp {
                    if viewModel.cloudAccount.requiresLoginGate {
                        MobileLoginGateView(cloudAccount: viewModel.cloudAccount)
                            .id(l10n.revision)
                            .transition(pageTransition)
                    } else {
                        rootContent.id(l10n.revision)
                            .transition(pageTransition)
                    }
                } else {
                    Color(uiColor: .systemBackground).ignoresSafeArea()
                    if viewModel.introComplete && !viewModel.launchCheckComplete {
                        ProgressView(l10n.t("update.checking"))
                    }
                }

                if !viewModel.introComplete {
                    LaunchIntroOverlayView(onFinished: viewModel.completeLaunchIntro)
                    .transition(.opacity)
                    .zIndex(100)
                }

                if let toast = viewModel.toastMessage, !toast.isEmpty {
                    VStack {
                        Spacer()
                        Text(toast)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(Color.black.opacity(0.84), in: Capsule())
                            .padding(.bottom, 32)
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(90)
                }
            }
            .animation(navigationAnimation, value: viewModel.canUseApp)
            .animation(navigationAnimation, value: viewModel.route)
            .animation(navigationAnimation, value: viewModel.activePinDetail?.id)
            .preferredColorScheme(viewModel.appearanceMode.colorScheme)
            .statusBarHidden(hideSystemOverlays)
            .persistentSystemOverlays(hideSystemOverlays ? .hidden : .automatic)
            .onChange(of: appDelegate.watchTarget, initial: true) { _, target in
                guard let target else { return }
                appDelegate.watchTarget = nil
                viewModel.openWatchNotification(target)
            }
            .onOpenURL { url in
                viewModel.handleIncomingURL(url)
            }
            .task { viewModel.startLaunchUpdateCheck() }
            .onChange(of: viewModel.canUseApp) { _, allowed in
                if allowed && scenePhase == .active { viewModel.handleSceneDidBecomeActive() }
            }
            .onChange(of: viewModel.cloudAccount.isLoggedIn) { _, loggedIn in
                if loggedIn && viewModel.canUseApp && scenePhase == .active {
                    viewModel.handleSceneDidBecomeActive()
                }
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    viewModel.handleSceneDidBecomeActive()
                } else if newPhase == .background {
                    viewModel.handleSceneDidEnterBackground()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)) { _ in
                viewModel.handleAppWillTerminate()
            }
            .sheet(isPresented: Binding(
                get: { viewModel.introComplete && viewModel.launchCheckComplete &&
                    (viewModel.requiredUpdate != nil || viewModel.launchUpdate != nil) },
                set: { if !$0 && viewModel.requiredUpdate == nil { viewModel.dismissLaunchUpdate() } }
            )) {
                if let update = viewModel.requiredUpdate ?? viewModel.launchUpdate {
                    updateDialog(update, required: viewModel.requiredUpdate != nil)
                }
            }
        }
    }

    private var navigationAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.32)
    }

    private var hideSystemOverlays: Bool {
        !viewModel.introComplete || (viewModel.canUseApp && viewModel.route == .remote)
    }

    private var pageTransition: AnyTransition {
        .asymmetric(insertion: .offset(y: 12).combined(with: .opacity), removal: .opacity)
    }

    private func updateDialog(_ update: MobileUpdateRelease, required: Bool) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(l10n.t(required ? "update.required_title" : "update.available_title"))
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(l10n.f(required ? "update.required_message" : "update.available", "v\(update.version)"))
                    .foregroundStyle(.secondary)
                if updateLinkFailed {
                    Text(l10n.t("update.install_failed")).foregroundStyle(.red)
                } else if case .failed(let error) = viewModel.updateState {
                    Text(l10n.t(error)).foregroundStyle(.secondary)
                }
                if viewModel.updateState == .checking {
                    ProgressView(l10n.t("update.checking"))
                }
                Button {
                    guard let url = URL(string: update.downloadURL) else {
                        updateLinkFailed = true
                        return
                    }
                    openURL(url) { accepted in updateLinkFailed = !accepted }
                } label: {
                    Text(l10n.t("update.now")).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.updateState == .checking)

                if required {
                    Button(l10n.t("update.retry_check")) {
                        updateLinkFailed = false
                        viewModel.checkForUpdates()
                    }
                    .disabled(viewModel.updateState == .checking)
                    Button(l10n.t("update.quit"), role: .cancel) { exit(EXIT_SUCCESS) }
                } else {
                    Button(l10n.t("update.remind_later")) { viewModel.dismissLaunchUpdate() }
                }
            }
            .padding(24)
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(required)
        .onAppear { updateLinkFailed = false }
    }

    @ViewBuilder
    private var rootContent: some View {
        switch viewModel.route {
        case .pairing:
            PairingView(viewModel: viewModel)
                .transition(pageTransition)
        case .home:
            HomeMonitorView(viewModel: viewModel)
                .transition(pageTransition)
        case .remote:
            RemoteWorkspaceView(viewModel: viewModel)
                .transition(pageTransition)
        }
    }
}
