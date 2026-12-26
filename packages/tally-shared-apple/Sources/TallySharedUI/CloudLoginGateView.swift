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

/// Official build Flight Deck native login gate shared by `Tally Agent` and `Tally Meeting`.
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
        productSubtitle: String = "代码等你，手机接手。",
        features: [CloudLoginFeatureItem] = [
            CloudLoginFeatureItem(
                title: "19+ Coding Agent 自动提醒",
                subtitle: "零配置接入 Claude Code、Codex、Antigravity、Cursor，待确认或完成时胶囊秒弹、一键跳回原窗口。"
            ),
            CloudLoginFeatureItem(
                title: "极速低延迟手机远控",
                subtitle: "局域网与 P2P 免费直连，离开工位随时手机接管审批、语音草稿直发与电脑端无缝衔接。"
            )
        ],
        footnote: String = "四端共享 Tally Cloud 账号 · 登录后自动同步绑定电脑与会员权益",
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

    private var stageGradient: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: paper.stageShadow, location: 0.0),
                .init(color: paper.stageBg, location: 0.55),
                .init(color: paper.stageBg, location: 1.0)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Sleek Flight Deck dark cockpit top strip
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(paper.stagePanel)
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(paper.stageHairline, lineWidth: 0.6)
                        )
                        .frame(width: 24, height: 24)
                    TallyLogo().frame(width: 15, height: 15)
                }
                Text("TALLY CLOUD")
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(Color(red: 0.71, green: 0.71, blue: 0.76))
                Spacer()
                HStack(spacing: 5) {
                    Circle()
                        .fill(paper.stateOk)
                        .overlay(Circle().strokeBorder(.white, lineWidth: 1.2))
                        .frame(width: 7, height: 7)
                    Text("Online")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(paper.stagePanel, in: Capsule())
                .overlay(Capsule().strokeBorder(paper.stageHairline, lineWidth: 0.5))
            }
            .padding(.horizontal, compactLayout ? 16 : 24)
            .frame(height: compactLayout ? 44 : 48)
            .background(paper.stageBg)
            .overlay(alignment: .bottom) { Rectangle().fill(paper.stageHairline).frame(height: 0.5) }

            if compactLayout {
                compactContent
            } else {
                wideContent
            }
        }
    }

    private var wideContent: some View {
        HStack(alignment: .center, spacing: 28) {
            VStack(alignment: .leading, spacing: 14) {
                cockpitBanner(compact: false)

                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(features.enumerated()), id: \.element.id) { idx, item in
                        if idx > 0 {
                            Rectangle().fill(paper.engraveDark).frame(height: 0.5).padding(.horizontal, 14)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title)
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(paper.ink)
                            Text(item.subtitle)
                                .font(.system(size: 12))
                                .foregroundStyle(paper.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(14)
                    }
                }
                .background(paper.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(paper.engraveDark, lineWidth: 0.6))

                Text(footnote)
                    .font(.system(size: 11))
                    .foregroundStyle(paper.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 380, alignment: .leading)

            authCard
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(paper.plateTop)
    }

    private var compactContent: some View {
        ScrollView {
            VStack(spacing: 14) {
                cockpitBanner(compact: true)
                authCard
                Text(footnote)
                    .font(.system(size: 11))
                    .foregroundStyle(paper.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(paper.plateTop)
    }

    private func cockpitBanner(compact: Bool) -> some View {
        ZStack(alignment: .bottomTrailing) {
            // Subtle Flight Deck hairline radar dial
            Canvas { ctx, size in
                let cx = size.width * 0.85
                let cy = size.height * 0.52
                let r = min(size.width, size.height) * 0.72
                let line = paper.stageHairline.opacity(0.75)
                for f in [0.4, 0.72, 1.0] {
                    let rr = r * f
                    ctx.stroke(
                        Path(ellipseIn: CGRect(x: cx - rr, y: cy - rr, width: rr * 2, height: rr * 2)),
                        with: .color(line),
                        lineWidth: f == 1.0 ? 0.9 : 0.5
                    )
                }
                var arc = Path()
                arc.move(to: CGPoint(x: cx - r * 0.7, y: cy + r * 0.35))
                arc.addQuadCurve(
                    to: CGPoint(x: cx + r * 0.55, y: cy - r * 0.3),
                    control: CGPoint(x: cx - r * 0.1, y: cy - r * 0.6)
                )
                ctx.stroke(arc, with: .color(.white.opacity(0.8)), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                let dot = CGRect(x: cx - 4, y: cy - r * 0.25 - 4, width: 8, height: 8)
                ctx.fill(Path(ellipseIn: dot), with: .color(paper.stateOk))
                ctx.stroke(Path(ellipseIn: dot), with: .color(.white), lineWidth: 1.2)
            }
            .allowsHitTesting(false)

            VStack(alignment: .leading, spacing: compact ? 4 : 6) {
                Text("CODING AGENT COMPANION")
                    .font(.system(size: 10, weight: .medium))
                    .tracking(0.8)
                    .foregroundStyle(Color(red: 0.47, green: 0.46, blue: 0.54))
                Text(productName)
                    .font(.system(size: compact ? 22 : 26, weight: .bold))
                    .tracking(-0.4)
                    .foregroundStyle(.white)
                Text(productSubtitle)
                    .font(.system(size: compact ? 12 : 13))
                    .foregroundStyle(Color(red: 0.71, green: 0.71, blue: 0.76))
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(compact ? 16 : 18)
        }
        .frame(minHeight: compact ? 104 : 122)
        .background(stageGradient, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(paper.stageHairline, lineWidth: 0.6)
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var authCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Capsule mode switcher
            HStack(spacing: 3) {
                ForEach(AuthMode.allCases) { mode in
                    let selected = authMode == mode
                    Button {
                        authMode = mode
                        cloud.errorMessage = nil
                    } label: {
                        Text(mode.rawValue)
                            .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected ? paper.ink : paper.secondary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 30)
                            .background(selected ? paper.surface : Color.clear, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(paper.well, in: Capsule())

            VStack(alignment: .leading, spacing: 11) {
                flightField(label: "用户名", icon: "person") {
                    TextField("4-32 位字母 / 数字 / 下划线", text: $username)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13.5, weight: .medium))
                }

                flightField(label: "密码", icon: "lock") {
                    HStack(spacing: 6) {
                        Group {
                            if showPassword {
                                TextField("6-18 位字符", text: $password)
                            } else {
                                SecureField("6-18 位字符", text: $password)
                            }
                        }
                        .textFieldStyle(.plain)
                        .font(.system(size: 13.5, weight: .medium))
                        Button {
                            showPassword.toggle()
                        } label: {
                            Image(systemName: showPassword ? "eye.slash" : "eye")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(paper.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(showPassword ? "隐藏密码" : "显示密码")
                    }
                }

                if authMode == .register {
                    flightField(label: "确认密码", icon: "lock") {
                        Group {
                            if showPassword {
                                TextField("再次输入密码", text: $confirmPassword)
                            } else {
                                SecureField("再次输入密码", text: $confirmPassword)
                            }
                        }
                        .textFieldStyle(.plain)
                        .font(.system(size: 13.5, weight: .medium))
                    }
                }

                if let err = cloud.errorMessage, !err.isEmpty {
                    HStack(spacing: 6) {
                        Circle().fill(paper.stateAlert).frame(width: 6, height: 6)
                        Text(err)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(paper.stateAlert)
                    }
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(paper.stateAlert.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else if !cloud.statusMessage.isEmpty {
                    Text(cloud.statusMessage)
                        .font(.system(size: 11.5))
                        .foregroundStyle(paper.secondary)
                }

                Button {
                    submitAuth()
                } label: {
                    HStack(spacing: 6) {
                        if cloud.isBusy {
                            ProgressView().controlSize(.small)
                        }
                        Text(authMode == .login ? "登录并进入工作台" : "注册并登录")
                    }
                }
                .buttonStyle(DingPinButtonStyle(.primary, size: .regular, fullWidth: true, palette: palette))
                .disabled(!canSubmit || cloud.isBusy)
                .keyboardShortcut(.defaultAction)
                .padding(.top, 2)
            }
        }
        .padding(18)
        .frame(maxWidth: compactLayout ? .infinity : 360)
        .background(paper.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(paper.engraveDark, lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.25 : 0.06), radius: 16, y: 6)
    }

    private func flightField<Content: View>(
        label: String,
        icon: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(paper.secondary)
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(paper.secondary)
                content()
            }
            .padding(.horizontal, 11)
            .frame(height: 38)
            .background(
                colorScheme == .dark ? paper.stageBg : paper.plateTop,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(paper.engraveDark, lineWidth: 0.75)
            )
        }
    }

    private var canSubmit: Bool {
        let trimmed = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4 else { return false }
        if authMode == .register {
            return password.count >= 6 && password.count <= 18 && confirmPassword == password
        }
        return password.count >= 6
    }

    private func submitAuth() {
        Task {
            do {
                if authMode == .register {
                    try await cloud.registerWithPassword(username: username, password: password)
                } else {
                    try await cloud.loginWithPassword(identifier: username, password: password)
                }
            } catch {
                cloud.errorMessage = error.localizedDescription
            }
        }
    }
}
