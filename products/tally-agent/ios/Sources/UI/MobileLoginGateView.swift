import SwiftUI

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
        let metal = palette.isDark ? BrushedReelTokens.dark : BrushedReelTokens.light

        ScrollView {
            VStack(spacing: 22) {
                // Porcelain Deck Serif Login Header
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        TallyLogo()
                            .frame(width: 32, height: 32)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        Text("Tally")
                            .font(.system(size: 20, weight: .medium, design: .serif))
                            .foregroundStyle(palette.ink)
                        Circle()
                            .fill(metal.signal)
                            .frame(width: 6, height: 6)
                        Spacer()
                        Text(cloudAccount.config.cloudURL.replacingOccurrences(of: "https://", with: ""))
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(metal.tertiary)
                    }

                    Text(activeMode == .login ? l10n.t("cloud.login.title", default: "欢迎回到 Tally") : "创建你的 Tally 账号")
                        .font(.system(size: 32, weight: .medium, design: .serif))
                        .tracking(-0.6)
                        .foregroundStyle(palette.ink)

                    Text(l10n.t("cloud.login.subtitle", default: "四端共享账号，登录后同步电脑设备、Agent 伴侣提醒与听助权益。"))
                        .font(.system(size: 15))
                        .lineSpacing(4)
                        .foregroundStyle(metal.label)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(metal.bubble, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                }

                // Main faceplate card
                VStack(alignment: .leading, spacing: 16) {
                    Picker("", selection: $activeMode) {
                        Text("登录账号").tag(AuthMode.login)
                        Text("注册新账号").tag(AuthMode.register)
                    }
                    .pickerStyle(.segmented)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("用户名")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.muted)
                        TextField("4-32 位字母、数字或下划线", text: $username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(.horizontal, 12)
                            .frame(minHeight: 46)
                            .background(palette.recessed, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.border, lineWidth: 1))
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("密码")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.muted)
                        HStack(spacing: 8) {
                            Group {
                                if showPassword {
                                    TextField(activeMode == .register ? "6-18 位密码" : "至少 6 位密码", text: $password)
                                } else {
                                    SecureField(activeMode == .register ? "6-18 位密码" : "至少 6 位密码", text: $password)
                                }
                            }
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            Button {
                                showPassword.toggle()
                            } label: {
                                Image(systemName: showPassword ? "eye.slash" : "eye")
                                    .foregroundStyle(palette.muted)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 12)
                        .frame(minHeight: 46)
                        .background(palette.recessed, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.border, lineWidth: 1))
                    }

                    if activeMode == .register {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("确认密码")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.muted)
                            Group {
                                if showPassword {
                                    TextField("再次输入密码", text: $confirmPassword)
                                } else {
                                    SecureField("再次输入密码", text: $confirmPassword)
                                }
                            }
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(.horizontal, 12)
                            .frame(minHeight: 46)
                            .background(palette.recessed, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.border, lineWidth: 1))
                        }
                    }

                    if let error = cloudAccount.errorMessage, !error.isEmpty {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(palette.vermilion)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(palette.vermilionSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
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
                            }
                            Text(activeMode == .login ? "登录并继续" : "注册并继续")
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(palette.ctaInk)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 52)
                        .background(canSubmit ? palette.ctaStart : palette.muted.opacity(0.35), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSubmit || cloudAccount.isBusy)
                }
                .padding(18)
                .background(ReelPlate())

                VStack(alignment: .leading, spacing: 10) {
                    featureRow(icon: "terminal", title: "Agent 伴侣 & 手机远控", subtitle: "Coding Agent 阻塞即时提醒，语音转草稿回复与一键远控", palette: palette)
                    EngravedLine()
                    featureRow(icon: "waveform", title: "会议总结 & 实时解答", subtitle: "手机变身物理副屏提词器，同步电脑端会议纪要", palette: palette)
                }
                .padding(16)
                .background(ReelPlate())
            }
            .padding(.horizontal, BrushedReelTokens.pageMargin)
            .padding(.vertical, 28)
        }
        .background {
            ZStack {
                palette.canvas
                BrushedReelBackdrop(isDark: palette.isDark)
            }
            .ignoresSafeArea()
        }
    }

    private var canSubmit: Bool {
        let idOK = !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if activeMode == .register {
            return idOK && password.count >= 6 && password.count <= 18 && password == confirmPassword
        }
        return idOK && password.count >= 6
    }

    private func featureRow(icon: String, title: String, subtitle: String, palette: DingPinMobilePalette) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(palette.azure)
                .frame(width: 34, height: 34)
                .background(palette.azureSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(palette.ink)
                Text(subtitle).font(.caption).foregroundStyle(palette.muted)
            }
        }
    }
}
