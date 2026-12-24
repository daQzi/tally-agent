import AppKit
import SwiftUI
import TallySharedCore

public struct CloudLoginFeatureItem: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String

    public init(title: String, subtitle: String) {
        self.id = title
        self.title = title
        self.subtitle = subtitle
    }
}

/// Official build full-window native login gate shared by `Tally Agent` and `Tally Meeting`.
public struct CloudLoginGateView: View {
    @Bindable public var cloud: CloudAccountManager
    public let palette: PrismPalette
    public let productName: String
    public let productSubtitle: String
    public let features: [CloudLoginFeatureItem]
    public let footnote: String
    public let compactLayout: Bool

    public init(
        cloud: CloudAccountManager,
        palette: PrismPalette,
        productName: String = "Tally Agent",
        productSubtitle: String = "Coding Agent 伴侣 · 极速手机远控",
        features: [CloudLoginFeatureItem] = [
            CloudLoginFeatureItem(
                title: "1. 19+ Coding Agent 自动提醒",
                subtitle: "零配置接入 Claude Code、Codex、Antigravity、Cursor，待确认或完成时胶囊秒弹、一键跳回原窗口。"
            ),
            CloudLoginFeatureItem(
                title: "2. 极速低延迟手机远控",
                subtitle: "局域网与 P2P 免费直连，离开工位随时手机接管审批、语音草稿直发与电脑端无缝衔接。"
            )
        ],
        footnote: String = "四端共享 Tally Cloud 账号，登录后自动同步绑定电脑与会员权益；Pro 卡密解锁跨网高速托管中继与 4 台主机。",
        compactLayout: Bool = false
    ) {
        self.cloud = cloud
        self.palette = palette
        self.productName = productName
        self.productSubtitle = productSubtitle
        self.features = features
        self.footnote = footnote
        self.compactLayout = compactLayout
    }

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

    public var body: some View {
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
            }
            .padding(.horizontal, compactLayout ? 16 : 28)
            .frame(height: compactLayout ? 44 : 48)
            .background(paper.plateTop)
            .overlay(alignment: .bottom) { Rectangle().fill(paper.hairlineSoft).frame(height: 0.5) }

            if compactLayout {
                compactContent
            } else {
                wideContent
            }
        }
    }

    private var wideContent: some View {
        HStack(alignment: .center, spacing: 36) {
                // Left: Brand & Dual-Line Value Prop
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 12) {
                        TallyLogo().frame(width: 44, height: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(productName)
                                .font(.system(size: 30, weight: .medium, design: .serif))
                                .foregroundStyle(paper.ink)
                            Text(productSubtitle)
                                .font(.system(size: 13))
                                .foregroundStyle(paper.secondary)
                        }
                    }

                    EngravedLine()

                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(features) { item in
                            featureCard(title: item.title, subtitle: item.subtitle)
                        }
                    }

                    Text(footnote)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.homeMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: 360, alignment: .leading)

                // Right: Native Username + Password Login / Register Card
                authCard
        }
        .padding(36)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.homeBackground)
    }

    private var compactContent: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                TallyLogo().frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(productName)
                        .font(.system(size: 20, weight: .medium, design: .serif))
                        .foregroundStyle(paper.ink)
                    Text(productSubtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(paper.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            authCard
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(palette.homeBackground)
    }

    private var authCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(authMode == .login ? "登录 Tally 账号" : "创建 Tally 账号")
                    .font(.system(size: compactLayout ? 18 : 22, weight: .medium, design: .serif))
                    .foregroundStyle(paper.ink)
                Text(authMode == .login ? "输入用户名与密码登录本机" : "用户名 4-32 位字母/数字/下划线，密码 6-18 位")
                    .font(.system(size: compactLayout ? 11 : 12.5))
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
        .padding(compactLayout ? 16 : 22)
        .frame(width: compactLayout ? nil : 360)
        .frame(maxWidth: compactLayout ? .infinity : nil)
        .background(palette.homeSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(palette.homeBorder, lineWidth: 0.8)
        )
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
                    try await cloud.registerWithPassword(username: u, password: pw)
                } else {
                    try await cloud.loginWithPassword(identifier: u, password: pw)
                }
            } catch {
                cloud.errorMessage = error.localizedDescription
            }
        }
    }
}
