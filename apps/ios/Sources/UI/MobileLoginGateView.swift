import SwiftUI

/// Flight Deck Login Gate for iOS (1:1 parity with Android MobileLoginGateScreen):
/// - Near-black cockpit stage (#1C1C1E -> #262436) with polar hairline backdrop & live green pill.
/// - Rising 28pt sheet with capsule login/register switch, hairline fields, and crisp 0.97 press CTA.
public struct MobileLoginGateView: View {
    public var cloudAccount: CloudAccountStore

    @Environment(\.colorScheme) private var colorScheme
    private let l10n = L10nStore.shared

    private enum AuthMode: Int, CaseIterable {
        case login = 0
        case register = 1
    }

    @State private var activeMode: AuthMode = .login
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var confirmPassword: String = ""
    @State private var showPassword: Bool = false

    public init(cloudAccount: CloudAccountStore) {
        self.cloudAccount = cloudAccount
    }

    public var body: some View {
        let palette = DingPinMobilePalette.palette(for: colorScheme)

        ZStack {
            FlightDeckStageBackground(palette: palette)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // Cockpit Stage Hero
                    ZStack(alignment: .bottomLeading) {
                        FlightDeckPolarDialBackdrop(
                            active: true,
                            accentColor: palette.stateOk,
                            palette: palette
                        )
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(spacing: 10) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(palette.surface)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                                .strokeBorder(palette.border, lineWidth: 0.6)
                                        )
                                        .frame(width: 32, height: 32)
                                    TallyLogo().frame(width: 20, height: 20)
                                }
                                Text("TALLY AGENT · CLOUD")
                                    .font(.system(size: 10, weight: .medium))
                                    .tracking(0.8)
                                    .foregroundStyle(palette.tertiary)
                                Spacer()
                                FlightDeckStatePill("Online", tone: .ok, palette: palette)
                            }

                            Spacer(minLength: 24)

                            VStack(alignment: .leading, spacing: 6) {
                                Text(l10n.t("app.tagline"))
                                    .font(.system(size: 26, weight: .bold))
                                    .tracking(-0.4)
                                    .foregroundStyle(palette.ink)
                                Text(l10n.t("mobile.login.subtitle_clean"))
                                    .font(.system(size: 13))
                                    .foregroundStyle(palette.muted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 18)
                    }
                    .frame(minHeight: 216)

                    // Rising 28pt Auth Sheet
                    FlightDeckRisingSheet(
                        title: activeMode == .login ? l10n.t("mobile.login.tab_login") : l10n.t("mobile.login.tab_register"),
                        meta: "Tally Cloud",
                        palette: palette
                    ) {
                        VStack(alignment: .leading, spacing: 14) {
                            // Capsule mode switcher
                            HStack(spacing: 3) {
                                authTab(.login, title: l10n.t("mobile.login.tab_login"), palette: palette)
                                authTab(.register, title: l10n.t("mobile.login.tab_register"), palette: palette)
                            }
                            .padding(3)
                            .background(palette.tabWell, in: Capsule())

                            flightField(
                                label: l10n.t("mobile.login.username"),
                                symbol: "person",
                                palette: palette
                            ) {
                                TextField("4–32 位字母 / 数字 / 下划线", text: $username)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .font(.system(size: 14.5, weight: .medium))
                                    .foregroundStyle(palette.ink)
                            }

                            flightField(
                                label: l10n.t("mobile.login.password"),
                                symbol: "lock",
                                palette: palette
                            ) {
                                HStack(spacing: 8) {
                                    Group {
                                        if showPassword {
                                            TextField("••••••••", text: $password)
                                        } else {
                                            SecureField("••••••••", text: $password)
                                        }
                                    }
                                    .font(.system(size: 14.5, weight: .medium))
                                    .foregroundStyle(palette.ink)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    Button {
                                        showPassword.toggle()
                                    } label: {
                                        Image(systemName: showPassword ? "eye.slash" : "eye")
                                            .font(.system(size: 14, weight: .medium))
                                            .foregroundStyle(palette.muted)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }

                            if activeMode == .register {
                                flightField(
                                    label: l10n.t("mobile.login.confirm_password"),
                                    symbol: "lock",
                                    palette: palette
                                ) {
                                    Group {
                                        if showPassword {
                                            TextField("••••••••", text: $confirmPassword)
                                        } else {
                                            SecureField("••••••••", text: $confirmPassword)
                                        }
                                    }
                                    .font(.system(size: 14.5, weight: .medium))
                                    .foregroundStyle(palette.ink)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                }
                            }

                            if let error = cloudAccount.errorMessage, !error.isEmpty {
                                HStack(spacing: 8) {
                                    Circle().fill(palette.stateAlert).frame(width: 7, height: 7)
                                    Text(error)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundStyle(palette.stateAlert)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(palette.vermilionSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }

                            Button {
                                Task {
                                    if activeMode == .login {
                                        _ = await cloudAccount.loginWithPassword(identifier: username, password: password)
                                    } else {
                                        _ = await cloudAccount.registerWithPassword(username: username, password: password)
                                    }
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    if cloudAccount.isBusy {
                                        ProgressView().tint(palette.ctaInk)
                                    } else {
                                        Image(systemName: "bolt.fill")
                                    }
                                    Text(activeMode == .login ? l10n.t("mobile.login.submit_login") : l10n.t("mobile.login.submit_register"))
                                }
                            }
                            .buttonStyle(
                                FlightDeckButtonStyle(
                                    background: canSubmit ? palette.ctaStart : palette.recessed,
                                    foreground: canSubmit ? palette.ctaInk : palette.muted
                                )
                            )
                            .disabled(!canSubmit || cloudAccount.isBusy)
                            .padding(.top, 2)
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                        .padding(.bottom, 36)
                    }
                }
            }
        }
    }

    private func authTab(_ mode: AuthMode, title: String, palette: DingPinMobilePalette) -> some View {
        let selected = activeMode == mode
        return Button {
            activeMode = mode
        } label: {
            Text(title)
                .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? palette.ink : palette.muted)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(selected ? palette.surface : .clear, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func flightField<Field: View>(
        label: String,
        symbol: String,
        palette: DingPinMobilePalette,
        @ViewBuilder field: () -> Field
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(palette.muted)
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(palette.muted)
                field()
            }
            .padding(.horizontal, 12)
            .frame(height: 46)
            .background(
                palette.isDark ? palette.stageBg : palette.canvas,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(palette.borderStrong, lineWidth: 0.75)
            )
        }
    }

    private var canSubmit: Bool {
        let idOK = !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if activeMode == .register {
            return idOK && password.count >= 6 && password.count <= 18 && password == confirmPassword
        }
        return idOK && password.count >= 6
    }
}
