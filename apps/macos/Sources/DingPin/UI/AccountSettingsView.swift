import DingPinCore
import SwiftUI

/// Settings -> Account, Free/Pro Membership, V1 Redeem Code Activation & Synced Devices.
struct AccountSettingsView: View {
    @Bindable var appState: AppState
    let palette: PrismPalette
    @Environment(\.colorScheme) private var colorScheme

    private var paper: BrushedReelTokens.Palette {
        colorScheme == .dark ? BrushedReelTokens.dark : BrushedReelTokens.light
    }

    @State private var redeemCodeInput: String = ""
    @State private var redeemFeedback: String = ""
    @State private var redeemFailed: Bool = false

    var body: some View {
        let cloud = appState.cloudAccount
        let payload = cloud.entitlementPayload

        VStack(alignment: .leading, spacing: 18) {
            if !cloud.isFeatureEnabled {
                SettingsCardGroup(
                    title: "开源自托管模式",
                    subtitle: "当前构建未注入 TALLY_CLOUD_URL，账号与云端权益模块已自动隐藏，所有本地与自带 Key 能力均可直接使用。",
                    palette: palette
                ) {
                    Text("如需连接 tally-cloud，请在编译或启动环境中注入 TALLY_CLOUD_URL 与 TALLY_CLOUD_ENTITLEMENT_PUBKEY。")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.homeMuted)
                        .padding(14)
                }
            } else {
                // 1. Account & Plan Plate
                SettingsCardGroup(
                    title: "账号与会员权益",
                    subtitle: cloud.isOfflineGraceMode
                        ? "当前处于 72 小时离线宽限期，本地签名校验有效"
                        : "权益配置与中继档位由 tally-cloud 动态签发，四端实时同步",
                    palette: palette
                ) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 8) {
                                    Text(cloud.user?.displayName.isEmpty == false ? cloud.user!.displayName : (cloud.user?.identifier ?? "未登录"))
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(palette.homeInk)
                                    Text(cloud.currentPlan.badgeLabel)
                                        .font(.system(size: 11, weight: .bold))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(
                                            cloud.isPro ? paper.strip : palette.homeSoftSelection,
                                            in: RoundedRectangle(cornerRadius: 4)
                                        )
                                        .foregroundStyle(cloud.isPro ? paper.readout : palette.homeMuted)
                                }
                                if let ident = cloud.user?.identifier, !ident.isEmpty {
                                    Text(
                                        cloud.planExpiresAtText.isEmpty
                                            ? ident
                                            : "\(ident) · Pro 有效期至 \(cloud.planExpiresAtText)"
                                    )
                                    .font(.system(size: 12))
                                    .foregroundStyle(palette.homeMuted)
                                }
                            }
                            Spacer()
                            Button("刷新权益") {
                                Task { await cloud.syncAccountStateSilently() }
                            }
                            .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                            Button("退出登录") {
                                Task { await cloud.logout() }
                            }
                            .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
                        }

                        EngravedLine()

                        // Quotas Grid
                        VStack(spacing: 10) {
                            quotaRow(
                                label: "托管 AI 解答与总结",
                                used: payload.usage.aiCreditsUsed,
                                total: payload.usage.aiCreditsTotal,
                                unit: "次"
                            )
                            quotaRow(
                                label: "云端高精度语音转写",
                                used: payload.usage.sttMinutesUsed,
                                total: payload.usage.sttMinutesTotal,
                                unit: "分钟"
                            )
                            quotaRow(
                                label: "已绑定电脑主机",
                                used: cloud.activeHostCount,
                                total: cloud.effectiveMaxBoundHosts,
                                unit: "台"
                            )
                        }

                        if cloud.isCurrentHostFrozen && !cloud.boundHostID.isEmpty {
                            HStack(spacing: 10) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                Text("本机超出当前套餐绑定上限（已冻结）。可一键设为生效设备，或兑换 Pro 解锁最多 4 台。")
                                    .font(.system(size: 12))
                                    .foregroundStyle(palette.homeInk)
                                Spacer()
                                Button(L10n.tr("hosts.activate_btn", default: "设为生效")) {
                                    Task { _ = await cloud.activateHost(hostID: cloud.boundHostID) }
                                }
                                .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
                                .disabled(cloud.isBusy)
                            }
                            .padding(10)
                            .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                        }

                        HStack {
                            Text("当前云端中继通道")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.homeMuted)
                            Spacer()
                            Text(
                                payload.features.proRelay
                                    ? "Pro 托管中继已解锁（\(cloud.config.cloudURL) · \(cloud.boundHostID.isEmpty ? "正在自动同步本机…" : (cloud.relayToken != nil ? "租约实时保活中" : "正在签发中继租约…"))）"
                                    : "Free 自动直连（局域网 / Tailscale / P2P 不限速；跨网需中继时可升级 Pro）"
                            )
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                            .foregroundStyle(palette.homeInk)
                        }
                    }
                    .padding(16)
                }

                // 2. V1 Redeem Code Activation
                SettingsCardGroup(
                    title: "卡密兑换 Pro 会员 / 额度包",
                    subtitle: "兑换成功后本机与 iOS / Android 同账号秒级同步 Pro 权益与高速中继，无需重启",
                    palette: palette
                ) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            TextField("输入卡密，如 TALLY-PRO-XXXX-XXXX-XXXX-XXXX-XXXX", text: $redeemCodeInput)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12.5, design: .monospaced))
                            Button(cloud.isBusy ? "兑换中…" : "立即兑换") {
                                submitRedeem()
                            }
                            .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
                            .disabled(cloud.isBusy || redeemCodeInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }

                        if !redeemFeedback.isEmpty {
                            Text(redeemFeedback)
                                .font(.system(size: 12))
                                .foregroundStyle(redeemFailed ? .red : .green)
                        }

                        if !cloud.redeemHistory.isEmpty {
                            EngravedLine()
                            ForEach(cloud.redeemHistory.prefix(5)) { record in
                                HStack {
                                    Text("\(record.code) · \(record.rewardLabel)")
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .foregroundStyle(palette.homeInk)
                                    Spacer()
                                    if record.addedDays > 0 {
                                        Text("+\(record.addedDays)天")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(palette.homeMuted)
                                    }
                                }
                            }
                        }
                    }
                    .padding(16)
                }

                // 3. Managed AI / STT Switch
                SettingsCardGroup(
                    title: "托管 AI 与转写通道",
                    subtitle: "开启后免填第三方 API Key 直接使用账号额度；关闭则回退至你在「AI 与扩展」配置的 BYOK 或本地模型",
                    palette: palette
                ) {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle(
                            "优先使用 Tally Cloud 托管 AI（会议总结与实时解答免配 Key）",
                            isOn: Binding(
                                get: { appState.persisted.listenConfig.useTallyCloudManagedAI },
                                set: {
                                    appState.persisted.listenConfig.useTallyCloudManagedAI = $0
                                    appState.schedulePersist()
                                }
                            )
                        )
                        Toggle(
                            "云端转写模式优先使用 Tally Cloud 托管语音识别",
                            isOn: Binding(
                                get: { appState.persisted.listenConfig.useTallyCloudManagedSTT },
                                set: {
                                    appState.persisted.listenConfig.useTallyCloudManagedSTT = $0
                                    appState.schedulePersist()
                                }
                            )
                        )
                    }
                    .font(.system(size: 12.5))
                    .padding(16)
                }

                // 4. Synced Account Devices & Bound Hosts
                let boundHostCount = cloud.syncedDevices.filter { $0.deviceRole == "host" && !$0.hostID.isEmpty }.count
                SettingsCardGroup(
                    title: "账号绑定电脑（\(boundHostCount) / \(cloud.effectiveMaxBoundHosts) 台 · 共 \(cloud.syncedDevices.count) 台设备）",
                    subtitle: "手机端登录同一账号后将自动发现已绑定电脑；解绑可立即释放配额",
                    palette: palette
                ) {
                    VStack(alignment: .leading, spacing: 10) {
                        if cloud.boundHostID.isEmpty {
                            HStack {
                                Text("本机尚未绑定到当前账号的远控主机名额。")
                                    .font(.system(size: 12))
                                    .foregroundStyle(palette.homeMuted)
                                Spacer()
                                Button("立即绑定本机") {
                                    Task { await cloud.ensureHostSelfRegistered(force: true) }
                                }
                                .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                                .disabled(cloud.isBusy)
                            }
                            EngravedLine()
                        }
                        if cloud.syncedDevices.isEmpty {
                            Text("暂未同步其他设备。")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.homeMuted)
                        } else {
                            ForEach(cloud.syncedDevices) { dev in
                                HStack(spacing: 10) {
                                    Circle()
                                        .fill(dev.isFrozenOverQuota ? Color.orange : (dev.online ? Color.green : palette.homeMuted.opacity(0.4)))
                                        .frame(width: 7, height: 7)
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(dev.deviceName)
                                                .font(.system(size: 12.5, weight: .medium))
                                                .foregroundStyle(palette.homeInk)
                                            if dev.isFrozenOverQuota {
                                                Text(L10n.tr("hosts.frozen_badge", default: "超出配额已冻结"))
                                                    .font(.system(size: 10, weight: .semibold))
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(Color.orange.opacity(0.16), in: Capsule())
                                                    .foregroundStyle(.orange)
                                            }
                                        }
                                        Text("\(dev.platform.uppercased()) · \(dev.deviceRole == "host" ? "电脑端" : "移动端")")
                                            .font(.system(size: 11))
                                            .foregroundStyle(palette.homeMuted)
                                    }
                                    Spacer()
                                    if dev.deviceRole == "host" && !dev.hostID.isEmpty {
                                        if dev.isFrozenOverQuota {
                                            Button(L10n.tr("hosts.activate_btn", default: "设为生效")) {
                                                Task { _ = await cloud.activateHost(hostID: dev.hostID) }
                                            }
                                            .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                                            .disabled(cloud.isBusy)
                                        }
                                        Button(L10n.tr("hosts.unbind_btn", default: "解绑")) {
                                            Task { _ = await cloud.unbindHost(hostID: dev.hostID) }
                                        }
                                        .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
                                        .disabled(cloud.isBusy)
                                    } else {
                                        Button("移除") {
                                            Task { await cloud.removeDevice(deviceID: dev.deviceID) }
                                        }
                                        .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
                                    }
                                }
                            }
                        }
                    }
                    .padding(16)
                }
            }
        }
    }

    private func quotaRow(label: String, used: Int, total: Int, unit: String) -> some View {
        let ratio = total > 0 ? min(1.0, Double(used) / Double(total)) : 0
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.homeMuted)
                Spacer()
                Text("\(used) / \(total) \(unit)")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(palette.homeInk)
            }
            ProgressView(value: ratio)
                .tint(appState.cloudAccount.isPro ? .green : palette.homeAccent)
        }
    }

    private func submitRedeem() {
        let raw = redeemCodeInput
        Task {
            do {
                let resp = try await appState.cloudAccount.redeemCode(raw)
                redeemFailed = false
                redeemFeedback = "兑换成功：\(resp.rewardLabel)"
                redeemCodeInput = ""
            } catch {
                redeemFailed = true
                redeemFeedback = error.localizedDescription
            }
        }
    }
}
