import AppKit
import DingPinCore
import SwiftUI

/// Official build full-window native login gate (PC defaults to login-first before entering workspace).
/// Connected directly to live `tally-cloud:password-v3` on `https://61.184.23.186`.
struct CloudLoginGateView: View {
    @Bindable var appState: AppState
    let palette: PrismPalette

    private enum AuthMode: String, CaseIterable, Identifiable {
        case login = "登录账号"
        case register = "注册新账号"
        var id: String { rawValue }
    }

    @Environment(\.colorScheme) private var colorScheme
    @State private var authMode: AuthMode = .login
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var confirmPassword: String = ""
    @State private var showPassword: Bool = false

    private var paper: BrushedReelTokens.Palette {
        colorScheme == .dark ? BrushedReelTokens.dark : BrushedReelTokens.light
    }

    var body: some View {
        let cloud = appState.cloudAccount
        VStack(spacing: 0) {
            // Porcelain Deck top quiet bar
            HStack(spacing: 10) {
                Circle()
                    .fill(paper.signal)
                    .frame(width: 8, height: 8)
                Text("Tally Cloud")
                    .font(.system(size: 14, weight: .medium, design: .serif))
                    .foregroundStyle(paper.ink)
                Spacer()
                Text(cloud.config.cloudURL.replacingOccurrences(of: "https://", with: ""))
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(paper.tertiary)
            }
            .padding(.horizontal, 28)
            .frame(height: 48)
            .background(paper.plateTop)
            .overlay(alignment: .bottom) { Rectangle().fill(paper.hairlineSoft).frame(height: 0.5) }

            HStack(alignment: .center, spacing: 36) {
                // Left: Brand & Dual-Line Value Prop
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 12) {
                        TallyLogo().frame(width: 44, height: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Tally")
                                .font(.system(size: 32, weight: .medium, design: .serif))
                                .foregroundStyle(paper.ink)
                            Text("Agent 伴侣 · 会议总结与实时解答")
                                .font(.system(size: 13))
                                .foregroundStyle(paper.secondary)
                        }
                    }

                    EngravedLine()

                    VStack(alignment: .leading, spacing: 10) {
                        featureCard(
                            title: "1. Agent 伴侣 & 手机远控",
                            subtitle: "原生接入 19+ 编程工具事件提醒，手机语音草稿直接回发，单窗远控随手接管。"
                        )
                        featureCard(
                            title: "2. 会议总结 & 实时解答",
                            subtitle: "双轨录音自动出纪要与待办；关键场合边听边出答案，支持隐身浮窗与手机副屏同步。"
                        )
                    }

                    Text("四端共享 Tally Cloud 账号，登录后自动同步会员权益与设备；Pro 会员通过卡密激活并自动启用专属高速中继。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.homeMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: 360, alignment: .leading)

                // Right: Native Username + Password Login / Register Card
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(authMode == .login ? "登录 Tally 账号" : "创建 Tally 账号")
                            .font(.system(size: 22, weight: .medium, design: .serif))
                            .foregroundStyle(paper.ink)
                        Text(authMode == .login ? "输入用户名与密码登录本机" : "用户名 4-32 位字母/数字/下划线，密码 6-18 位")
                            .font(.system(size: 12.5))
                            .foregroundStyle(paper.secondary)
                    }

                    Picker("认证方式", selection: $authMode) {
                        ForEach(AuthMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .onChange(of: authMode) { _, _ in
                        cloud.errorMessage = nil
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        TextField("用户名（如 tally_dev01）", text: $username)
                            .textFieldStyle(.roundedBorder)

                        HStack(spacing: 6) {
                            Group {
                                if showPassword {
                                    TextField("密码（6-18 位）", text: $password)
                                } else {
                                    SecureField("密码（6-18 位）", text: $password)
                                }
                            }
                            .textFieldStyle(.roundedBorder)
                            Button {
                                showPassword.toggle()
                            } label: {
                                Image(systemName: showPassword ? "eye.slash" : "eye")
                                    .foregroundStyle(palette.homeMuted)
                            }
                            .buttonStyle(.plain)
                            .help(showPassword ? "隐藏密码" : "显示密码")
                        }

                        if authMode == .register {
                            Group {
                                if showPassword {
                                    TextField("再次输入密码确认", text: $confirmPassword)
                                } else {
                                    SecureField("再次输入密码确认", text: $confirmPassword)
                                }
                            }
                            .textFieldStyle(.roundedBorder)
                        }

                        if let err = cloud.errorMessage, !err.isEmpty {
                            Text(err)
                                .font(.system(size: 12))
                                .foregroundStyle(.red)
                                .fixedSize(horizontal: false, vertical: true)
                        } else if !cloud.statusMessage.isEmpty {
                            Text(cloud.statusMessage)
                                .font(.system(size: 12))
                                .foregroundStyle(palette.homeMuted)
                        }

                        Button {
                            submitAuth()
                        } label: {
                            HStack {
                                if cloud.isBusy {
                                    ProgressView().controlSize(.small)
                                }
                                Text(authMode == .login ? "登录并进入工作台" : "注册并进入工作台")
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .buttonStyle(DingPinButtonStyle(.primary, size: .regular, palette: palette))
                        .disabled(cloud.isBusy || !canSubmit)
                    }
                }
                .padding(22)
                .frame(width: 360)
                .background(palette.homeSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(palette.homeBorder, lineWidth: 0.8)
                )
            }
            .padding(36)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.homeBackground)
        }
    }

    private var canSubmit: Bool {
        let u = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !u.isEmpty, password.count >= 6 else { return false }
        if authMode == .register {
            return password.count >= 6 && password.count <= 18 && password == confirmPassword
        }
        return true
    }

    private func featureCard(title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.homeInk)
            Text(subtitle)
                .font(.system(size: 12))
                .foregroundStyle(palette.homeMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.homeSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(palette.homeBorder, lineWidth: 0.6)
        )
    }

    private func submitAuth() {
        let u = username
        let pw = password
        let isReg = (authMode == .register)
        Task {
            do {
                if isReg {
                    try await appState.cloudAccount.registerWithPassword(username: u, password: pw)
                } else {
                    try await appState.cloudAccount.loginWithPassword(identifier: u, password: pw)
                }
            } catch {
                appState.cloudAccount.errorMessage = error.localizedDescription
            }
        }
    }
}
