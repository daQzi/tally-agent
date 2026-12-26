import TallySharedUI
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
    @State private var selectedOfferID: String = ""
    @State private var selectedPaymentMethod: String = "alipay"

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
                                            cloud.isPro ? paper.chipSage : palette.homeSoftSelection,
                                            in: RoundedRectangle(cornerRadius: 4)
                                        )
                                        .foregroundStyle(cloud.isPro ? paper.chipSageInk : palette.homeMuted)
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

                        VStack(alignment: .leading, spacing: 3) {
                            Text("当前云端中继通道")
                                .font(.system(size: 11.5))
                                .foregroundStyle(palette.homeMuted)
                            Text(
                                payload.features.proRelay
                                    ? "Pro 托管中继已解锁（\(cloud.boundHostID.isEmpty ? "正在自动同步本机…" : (cloud.relayToken != nil ? "租约实时保活中" : "正在签发中继租约…"))）"
                                    : "Free 自动直连（局域网 / Tailscale / P2P 不限速；跨网需中继时可升级 Pro）"
                            )
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(palette.homeInk)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(16)
                }

                // 1.5 Free 7-Day Pro Trial (password & email accounts, once per account)
                if !cloud.isPro && cloud.trialAvailable {
                    SettingsCardGroup(
                        title: "7 天免费 Pro 体验",
                        subtitle: "零绑卡体验 4 台电脑绑定、全球多节点高速中继与跨网远程终端。",
                        palette: palette
                    ) {
                        HStack(spacing: 12) {
                            Text("新账号限领 1 次，到期自动回退免费版，不会扣费。")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.homeMuted)
                            Spacer()
                            Button(cloud.isBusy ? "领取中…" : "免费领取 7 天 Pro") {
                                Task {
                                    do {
                                        let ok = try await cloud.claimFreeTrial()
                                        redeemFailed = !ok
                                        redeemFeedback = ok ? "7 天 Pro 免费试用已生效！" : "试用已领取，请点击刷新同步。"
                                    } catch {
                                        redeemFailed = true
                                        redeemFeedback = error.localizedDescription
                                    }
                                }
                            }
                            .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
                            .disabled(cloud.isBusy)
                        }
                        .padding(14)
                    }
                }

                // 2. Online Pro Upgrade (Epay) + V1 Redeem Code Activation
                if !cloud.epayOffers.isEmpty {
                    let activeOffer = cloud.epayOffers.first(where: { $0.offerID == selectedOfferID })
                        ?? cloud.epayOffers.first(where: \.recommended)
                        ?? cloud.epayOffers.first
                    let methods = (activeOffer?.paymentMethods.isEmpty == false) ? activeOffer!.paymentMethods : ["alipay", "wxpay"]
                    SettingsCardGroup(
                        title: cloud.isPro ? "在线续费 Tally Pro（易支付）" : "在线开通 Tally Pro（易支付）",
                        subtitle: "一次性买断有效期 · 不自动续费 · 支付成功后四端秒级同步 4 台主机与官方高速中继",
                        palette: palette
                    ) {
                        VStack(alignment: .leading, spacing: 12) {
                            if let order = cloud.activeCheckoutOrder {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("等待易支付回执 · 订单 \(order.orderID)")
                                            .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                                            .foregroundStyle(palette.homeInk)
                                        Text("完成付款后点击右侧「立即核验」，Pro 权益将自动同步生效。")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(palette.homeMuted)
                                    }
                                    Spacer()
                                    if let url = URL(string: order.checkoutURL), !order.checkoutURL.isEmpty {
                                        Button("重新打开") { NSWorkspace.shared.open(url) }
                                            .buttonStyle(DingPinButtonStyle(.secondary, size: .compact, palette: palette))
                                    }
                                    Button(cloud.isBusy ? "核验中…" : "立即核验") {
                                        Task {
                                            do {
                                                let ok = try await cloud.verifyOrderPayment(orderID: order.orderID)
                                                redeemFailed = !ok
                                                redeemFeedback = ok ? "支付核验通过，Tally Pro 会员已生效！" : "暂未收到支付成功回执，请稍后重试。"
                                            } catch {
                                                redeemFailed = true
                                                redeemFeedback = error.localizedDescription
                                            }
                                        }
                                    }
                                    .buttonStyle(DingPinButtonStyle(.primary, size: .compact, palette: palette))
                                    .disabled(cloud.isBusy)
                                    Button("取消") { cloud.clearActiveCheckoutOrder() }
                                        .buttonStyle(DingPinButtonStyle(.subtle, size: .compact, palette: palette))
                                }
                                .padding(12)
                                .background(paper.stateCaution.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(paper.stateCaution.opacity(0.45), lineWidth: 0.75))
                            } else if let offer = activeOffer {
                                HStack(spacing: 10) {
                                    ForEach(cloud.epayOffers.prefix(3)) { item in
                                        let isSel = item.offerID == offer.offerID
                                        Button {
                                            selectedOfferID = item.offerID
                                        } label: {
                                            VStack(alignment: .leading, spacing: 4) {
                                                HStack {
                                                    Text(item.title.isEmpty ? "\(item.durationDays)天 Pro" : item.title)
                                                        .font(.system(size: 12.5, weight: .semibold))
                                                        .foregroundStyle(paper.ink)
                                                    Spacer()
                                                    if !item.badge.isEmpty {
                                                        Text(item.badge)
                                                            .font(.system(size: 10, weight: .semibold))
                                                            .foregroundStyle(item.recommended ? Color.white : Color(red: 0.067, green: 0.067, blue: 0.078))
                                                            .padding(.horizontal, 6)
                                                            .padding(.vertical, 2)
                                                            .background(item.recommended ? paper.stateOk : paper.stateCaution, in: Capsule())
                                                    }
                                                }
                                                HStack(alignment: .lastTextBaseline, spacing: 6) {
                                                    Text(item.displayPriceYuan)
                                                        .font(.system(size: 20, weight: .bold).monospacedDigit())
                                                        .foregroundStyle(paper.ink)
                                                    if let orig = item.displayOriginalYuan {
                                                        Text(orig)
                                                            .font(.system(size: 11).monospacedDigit())
                                                            .strikethrough()
                                                            .foregroundStyle(paper.secondary)
                                                    }
                                                }
                                                Text(item.subtitle.isEmpty ? "\(item.durationDays) 天有效期" : item.subtitle)
                                                    .font(.system(size: 11))
                                                    .foregroundStyle(paper.secondary)
                                                    .lineLimit(1)
                                            }
                                            .padding(12)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .background(isSel ? paper.selectedViolet.opacity(0.12) : paper.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                    .strokeBorder(isSel ? paper.selectedViolet : paper.engraveDark, lineWidth: isSel ? 1.5 : 0.75)
                                            )
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }

                                HStack(spacing: 10) {
                                    HStack(spacing: 3) {
                                        ForEach(methods, id: \.self) { method in
                                            let sel = method == selectedPaymentMethod
                                            Button {
                                                selectedPaymentMethod = method
                                            } label: {
                                                Text(method == "alipay" ? "支付宝" : (method == "wxpay" ? "微信支付" : method.uppercased()))
                                                    .font(.system(size: 12, weight: sel ? .semibold : .medium))
                                                    .foregroundStyle(sel ? paper.ink : paper.secondary)
                                                    .padding(.horizontal, 12)
                                                    .padding(.vertical, 5)
                                                    .background(sel ? paper.surface : Color.clear, in: Capsule())
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                    .padding(3)
                                    .background(paper.well, in: Capsule())

                                    Spacer()
                                    Button(cloud.isBusy ? "创建订单中…" : "立即开通 · \(offer.displayPriceYuan)") {
                                        Task {
                                            do {
                                                let created = try await cloud.createEpayOrder(offerID: offer.offerID, paymentMethod: selectedPaymentMethod)
                                                if let url = URL(string: created.checkoutURL), !created.checkoutURL.isEmpty {
                                                    NSWorkspace.shared.open(url)
                                                }
                                            } catch {
                                                redeemFailed = true
                                                redeemFeedback = error.localizedDescription
                                            }
                                        }
                                    }
                                    .buttonStyle(DingPinButtonStyle(.primary, size: .regular, palette: palette))
                                    .disabled(cloud.isBusy)
                                }
                            }
                        }
                        .padding(16)
                    }
                }

                // 3. V1 Redeem Code Activation
                SettingsCardGroup(
                    title: "卡密兑换 Pro 会员 / 额度包",
                    subtitle: "兑换成功后本机与 iOS / Android 同账号秒级同步 Pro 权益与高速中继，无需重启",
                    palette: palette
                ) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            TextField("输入卡密，如 TALLY-PRO-XXXX-XXXX-XXXX-XXXX-XXXX", text: $redeemCodeInput)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                                .padding(.horizontal, 10)
                                .frame(height: 34)
                                .background(paper.plateTop, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(paper.engraveDark, lineWidth: 0.75))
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

                // 3. Synced Account Devices & Bound Hosts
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
