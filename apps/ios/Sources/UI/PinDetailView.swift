import SwiftUI
import UIKit

public struct PinDetailView: View {
    @Bindable public var viewModel: MobileSessionViewModel
    public let pin: CompanionPinSummary
    @Environment(\.colorScheme) private var colorScheme
    private let l10n = L10nStore.shared
    @State private var keyword = ""
    @State private var expandedEntryID: String?
    @State private var expandedCardIDs: Set<String> = []
    @State private var showUnpinConfirm = false
    @State private var showFinishConfirm = false
    @State private var lightboxImageBase64: String?

    public init(viewModel: MobileSessionViewModel, pin: CompanionPinSummary) {
        self.viewModel = viewModel
        self.pin = pin
    }

    public var body: some View {
        let palette = DingPinMobilePalette.palette(for: colorScheme)
        let ruleState = viewModel.watchRules[pin.id]
        let bot = ruleState?.live?.bot
        let formatted = PinDetailTimelineFormatter.build(
            pinAppName: pin.appName,
            pinTitle: pin.title,
            timelineItems: ruleState?.timelineItems ?? [],
            bot: bot
        )
        let displayItems = formatted.entries
        let summaryNote = formatted.summaryNote
        let unreadIDs = unreadEntryIDs(bot: bot, ruleState: ruleState, formatted: displayItems)
        let canMarkRead = viewModel.allowControl && viewModel.follows != nil && !unreadIDs.isEmpty
        let showBotBar = bot != nil && (!(bot?.id.isEmpty ?? true) || !(bot?.profiles.isEmpty ?? true) || !(bot?.status.isEmpty ?? true))
        let hasActiveBot = !(bot?.id.isEmpty ?? true) && bot?.paused == false

        VStack(spacing: 0) {
            topNavigationBar(palette: palette, bot: bot)

            if viewModel.hostScreenLocked {
                HStack(spacing: 8) {
                    Text(l10n.t("home.locked_banner"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(palette.amber)
                    Spacer()
                    Button(l10n.t("home.wake_short")) {
                        viewModel.wakeHostDisplay()
                    }
                    .font(.caption.bold())
                    .foregroundStyle(palette.amber)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(palette.amberSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.horizontal, 14)
                .padding(.top, 4)
            }

            Rectangle().fill(palette.border).frame(height: 0.5)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if let bot, showBotBar {
                            taskHeroCard(bot, palette: palette, canMarkRead: canMarkRead)
                        }

                        if let preset = bot?.quickStart, !preset.isEmpty, bot?.id.isEmpty == true, viewModel.allowControl {
                            quickStart(preset, palette)
                        }

                        if let summaryNote {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(l10n.t("detail.summary_title"))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(palette.muted)
                                MobileMarkdownView(markdown: summaryNote, palette: palette, collapsible: true) { _ in
                                    viewModel.showToast(l10n.t("detail.copied"))
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(palette.border, lineWidth: 0.8)
                            )
                        }

                        if !displayItems.isEmpty {
                            HStack {
                                Text(l10n.t("detail.activity_feed") + " · \(displayItems.count)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(palette.muted)
                                Spacer()
                                if canMarkRead && !showBotBar {
                                    Button(l10n.t("workspace.read_all")) {
                                        viewModel.markPinAllRead(pin.id)
                                    }
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(palette.azure)
                                }
                            }
                            .padding(.top, 2)
                        }

                        if displayItems.isEmpty && summaryNote == nil && bot?.quickStart == nil {
                            emptyActivityCard(palette: palette, hasActiveBot: hasActiveBot)
                        }

                        ForEach(Array(displayItems.enumerated()), id: \.element.id) { index, entry in
                            let item = entry.item
                            let isUnread = unreadIDs.contains(item.id) || entry.isUnread
                            let isSelected = viewModel.selectedEntryID == item.id
                            let isCardExpanded = isUnread || isSelected || index == 0 || expandedCardIDs.contains(item.id) || item.kind == "user"
                            if isCardExpanded {
                                watchTimelineCard(
                                    entry: entry,
                                    isUnread: isUnread,
                                    isSelected: isSelected,
                                    canCollapse: !isUnread && !isSelected && index != 0 && item.kind != "user",
                                    palette: palette
                                )
                                .id(item.id)
                            } else {
                                compactTimelineRow(
                                    entry: entry,
                                    palette: palette
                                )
                                .id(item.id)
                            }
                        }
                    }
                    .padding(BrushedReelTokens.pageMargin)
                }
                .scrollDismissesKeyboard(.interactively)
                .task(id: viewModel.selectedEntryID) {
                    if let id = viewModel.selectedEntryID {
                        expandedEntryID = id
                        expandedCardIDs.insert(id)
                        proxy.scrollTo(id, anchor: .top)
                    }
                }
            }
        }
        .background { BrushedReelBackdrop(isDark: palette.isDark).ignoresSafeArea(edges: .bottom) }
        .onChange(of: pin.id) { _, _ in keyword = ""; expandedEntryID = nil; expandedCardIDs.removeAll() }
        .onChange(of: bot?.id) { _, _ in keyword = "" }
        .fullScreenCover(item: Binding(
            get: { lightboxImageBase64.map { IdentifiedString(value: $0) } },
            set: { lightboxImageBase64 = $0?.value }
        )) { wrapped in
            ZStack {
                Color.black.ignoresSafeArea()
                VStack {
                    HStack {
                        Spacer()
                        Button(l10n.t("detail.close_preview")) {
                            lightboxImageBase64 = nil
                        }
                        .font(.subheadline.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.white.opacity(0.2), in: RoundedRectangle(cornerRadius: 3))
                    }
                    .padding()
                    Spacer()
                    Base64ThumbnailView(base64: wrapped.value, contentMode: .fit)
                        .padding()
                    Spacer()
                }
            }
        }
        .alert(l10n.t("bot.finish"), isPresented: $showFinishConfirm) {
            Button(l10n.t("bot.finish"), role: .destructive) {
                if let botID = bot?.id, !botID.isEmpty {
                    viewModel.updateLiveTask(pin.id, "botFinish", value: botID)
                }
            }
            Button(l10n.t("btn.cancel"), role: .cancel) {}
        } message: {
            Text(pin.appName + (bot?.name.isEmpty == false ? " · \(bot?.name ?? "")" : ""))
        }
        .alert(l10n.t("detail.unpin_confirm_title"), isPresented: $showUnpinConfirm) {
            Button(l10n.t("detail.unpin_confirm_ok"), role: .destructive) {
                viewModel.closeRemotePin(pin.id)
            }
            Button(l10n.t("btn.cancel"), role: .cancel) {}
        } message: {
            Text(l10n.f("detail.unpin_confirm_msg", pin.appName))
        }
    }

    private func topNavigationBar(palette: DingPinMobilePalette, bot: BotLive?) -> some View {
        let hasBot = bot?.id.isEmpty == false
        let isPaused = hasBot && bot?.paused == true
        let waiting = isWaitingStatus(bot?.status ?? "")
        let activeRunning = !isPaused && (hasBot || pin.isWatching == true || pin.isListening == true)
        let dotColor: Color = waiting ? palette.amber : activeRunning ? palette.emerald : palette.muted.opacity(0.55)
        let conciseStatus = isPaused
            ? l10n.t("activity.paused")
            : (activeRunning ? l10n.t("home.watching_on") : l10n.t("detail.status_standby"))
        let cleanTitle = pin.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let subtitle = (!cleanTitle.isEmpty && cleanTitle != pin.appName) ? cleanTitle : conciseStatus

        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    viewModel.closePinDetail()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(palette.ink)
                        .frame(width: 42, height: 42)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(l10n.t("common.back"))

                Base64AppIconBadge(base64: pin.iconBase64, fallbackName: pin.appName, size: 30, palette: palette)

                VStack(alignment: .leading, spacing: 2) {
                    Menu {
                        ForEach(viewModel.watchedPins) { target in
                            Button { viewModel.openPinDetail(target.id) } label: {
                                Label(target.appName + " · " + target.title, systemImage: target.id == pin.id ? "checkmark" : "macwindow")
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(pin.appName).font(.headline.weight(.semibold)).lineLimit(1)
                            Image(systemName: "chevron.down").font(.caption2.bold()).foregroundStyle(palette.muted)
                        }
                        .foregroundStyle(palette.ink)
                        .frame(minHeight: 28)
                    }
                    .buttonStyle(.plain)

                    HStack(spacing: 5) {
                        OpticalHaloDot(
                            color: dotColor,
                            isActive: activeRunning && !waiting,
                            size: 5.5
                        )
                        Text(subtitle)
                            .font(.caption2)
                            .foregroundStyle(palette.muted)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                HStack(spacing: 0) {
                    Button {
                        viewModel.openWatchedPinRemote(pin, entryID: viewModel.selectedEntryID ?? bot?.pending.last?.id)
                    } label: {
                        Image(systemName: "macwindow")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.azure)
                            .frame(width: 42, height: 42)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(l10n.t("detail.enter_remote"))

                    Rectangle()
                        .fill(palette.border)
                        .frame(width: 0.8, height: 16)

                    Menu {
                        if let bot, !bot.id.isEmpty {
                            Button(role: .destructive) {
                                showFinishConfirm = true
                            } label: {
                                Label(l10n.t("bot.finish"), systemImage: "stop.circle")
                            }
                            .disabled(!viewModel.allowControl)
                            Divider()
                        }
                        Button(role: .destructive) {
                            showUnpinConfirm = true
                        } label: {
                            Label(l10n.t("detail.unpin_app"), systemImage: "xmark.circle")
                        }
                        .disabled(!viewModel.allowControl)
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.ink)
                            .frame(width: 42, height: 42)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(l10n.t("common.more"))
                }
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(palette.border, lineWidth: 0.8))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(minHeight: 56)
            .background(palette.canvas)
        }
    }

    private func taskHeroCard(_ bot: BotLive, palette: DingPinMobilePalette, canMarkRead: Bool) -> some View {
        let hasID = !bot.id.isEmpty
        let waiting = isWaitingStatus(bot.status)
        let dotColor: Color = waiting ? palette.amber : (!bot.paused && hasID) ? palette.emerald : palette.muted.opacity(0.6)
        let pillText = bot.paused
            ? l10n.t("activity.paused")
            : (hasID ? l10n.t("home.watching_on") : (bot.status.isEmpty ? l10n.t("detail.status_standby") : bot.status))
        let pillFg: Color = waiting ? palette.amber : (!bot.paused && hasID) ? palette.emerald : palette.muted
        let pillBg: Color = waiting ? palette.amberSoft : (!bot.paused && hasID) ? palette.emeraldSoft : palette.recessed
        let cleanFocus = bot.focus.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasActions = (hasID && viewModel.allowControl) || (!bot.profiles.isEmpty && viewModel.allowControl) || canMarkRead

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 7.5, height: 7.5)
                Text(bot.name.isEmpty ? pin.appName : bot.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(pillText)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(pillFg)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(pillBg, in: Capsule())
            }

            if !bot.status.isEmpty && bot.status != pillText {
                Text(bot.status)
                    .font(.caption)
                    .foregroundStyle(waiting ? palette.amber : palette.muted)
                    .lineLimit(1)
            }

            if !cleanFocus.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "scope")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.azure)
                        .padding(.top, 2)
                    Text(cleanFocus)
                        .font(.caption)
                        .foregroundStyle(palette.ink)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(palette.recessed, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if hasActions {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if hasID && viewModel.allowControl {
                            Button {
                                viewModel.updateLiveTask(pin.id, bot.paused ? "botResume" : "botPause", value: bot.id)
                            } label: {
                                Label(
                                    l10n.t(bot.paused ? "bot.resume" : "bot.pause"),
                                    systemImage: bot.paused ? "play.fill" : "pause.fill"
                                )
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(bot.paused ? palette.azure : palette.ink)
                                .padding(.horizontal, 11)
                                .frame(minHeight: 34)
                                .background(bot.paused ? palette.azureSoft : palette.recessed, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(bot.paused && bot.canResume == false)
                        }

                        if !bot.profiles.isEmpty && viewModel.allowControl {
                            Menu {
                                ForEach(bot.profiles.keys.sorted(), id: \.self) { key in
                                    Button(bot.profiles[key] ?? "") {
                                        viewModel.updateLiveTask(pin.id, "botStart", value: key)
                                    }
                                }
                            } label: {
                                Label(
                                    l10n.t(bot.quickStart == nil ? "bot.start" : "follow.saved"),
                                    systemImage: "sparkles"
                                )
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.azure)
                                .padding(.horizontal, 11)
                                .frame(minHeight: 34)
                                .background(palette.azureSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            }
                        }

                        if canMarkRead {
                            Button {
                                viewModel.markPinAllRead(pin.id)
                            } label: {
                                Label(l10n.t("workspace.read_all"), systemImage: "checkmark.circle")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(palette.emerald)
                                    .padding(.horizontal, 11)
                                    .frame(minHeight: 34)
                                    .background(palette.emeraldSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(palette.border, lineWidth: 0.8)
        )
        .shadow(color: palette.isDark ? .clear : Color.black.opacity(0.03), radius: 4, y: 1.5)
    }

    private func quickStart(_ preset: String, _ palette: DingPinMobilePalette) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(preset).font(.headline).foregroundStyle(palette.ink)
            Text(l10n.t("follow.scope")).font(.subheadline).foregroundStyle(palette.muted)
            TextField(l10n.t("follow.keyword"), text: $keyword)
                .textFieldStyle(.roundedBorder).onChange(of: keyword) { _, value in
                    if value.count > 180 { keyword = String(value.prefix(180)) }
                }
            Button { viewModel.follow("start", pin: pin.id, keyword: keyword) } label: {
                Text(l10n.t("bot.start")).font(.headline).frame(maxWidth: .infinity, minHeight: 46)
                    .foregroundStyle(palette.ctaInk).background(palette.ctaStart, in: .rect(cornerRadius: 12))
            }.buttonStyle(.plain).disabled(viewModel.hostScreenLocked)
        }.padding(16).background(ReelPlate())
    }

    private func emptyActivityCard(palette: DingPinMobilePalette, hasActiveBot: Bool) -> some View {
        VStack(spacing: 10) {
            Image(systemName: hasActiveBot ? "eye" : "bell.slash")
                .font(.system(size: 28))
                .foregroundStyle(hasActiveBot ? palette.emerald : palette.muted)
            Text(hasActiveBot ? l10n.t("home.watching_on") : l10n.t("workspace.no_rules"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.ink)
            Text(hasActiveBot
                 ? l10n.t("workspace.no_rules")
                 : l10n.t(viewModel.allowControl ? "bot.companion_hint" : "follow.readonly"))
                .font(.caption)
                .multilineTextAlignment(.center)
                .foregroundStyle(palette.muted)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 18)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(palette.border, lineWidth: 0.8)
        )
    }

    private func compactTimelineRow(
        entry: FormattedTimelineEntry,
        palette: DingPinMobilePalette
    ) -> some View {
        let item = entry.item
        let dotColor: Color = item.severity == "critical" ? palette.vermilion : palette.muted.opacity(0.5)
        return Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                _ = expandedCardIDs.insert(item.id)
            }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6.5, height: 6.5)
                    .padding(.top, 5)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(entry.cleanedHeadline)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                        if let tag = entry.statusTag {
                            statusBadgePill(tag: tag, tone: entry.statusTone, palette: palette)
                        }
                        if entry.repeatCount > 1 {
                            repeatBadgePill(count: entry.repeatCount, palette: palette)
                        }
                        Spacer(minLength: 4)
                        if !item.timeText.isEmpty {
                            Text(item.timeText)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(palette.muted)
                        }
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(palette.muted)
                    }
                    if !entry.previewText.isEmpty {
                        Text(entry.previewText)
                            .font(.caption)
                            .foregroundStyle(palette.muted)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.surface.opacity(0.82), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(palette.border, lineWidth: 0.7)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func watchTimelineCard(
        entry: FormattedTimelineEntry,
        isUnread: Bool,
        isSelected: Bool,
        canCollapse: Bool,
        palette: DingPinMobilePalette
    ) -> some View {
        let item = entry.item
        if item.kind == "user" {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(entry.cleanedHeadline) · \(item.timeText)")
                    .font(.caption)
                    .foregroundStyle(palette.muted)
                Text(entry.cleanedMarkdown)
                    .font(.body.weight(.medium))
                    .foregroundStyle(palette.ink)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(palette.azureSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        } else {
            let isCrit = item.severity == "critical"
            let dotColor: Color = isCrit ? palette.vermilion : isUnread ? palette.azure : palette.muted.opacity(0.45)
            let borderColor: Color = (isCrit && isUnread)
                ? palette.vermilion.opacity(0.45)
                : (isUnread || isSelected) ? palette.azure.opacity(0.38) : palette.border
            let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
            let richContent = entry.cleanedMarkdown

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 6.5, height: 6.5)
                    Text(entry.cleanedHeadline)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                    if let tag = entry.statusTag {
                        statusBadgePill(tag: tag, tone: entry.statusTone, palette: palette)
                    }
                    if entry.repeatCount > 1 {
                        repeatBadgePill(count: entry.repeatCount, palette: palette)
                    }
                    Spacer(minLength: 6)
                    if !item.timeText.isEmpty {
                        Text(item.timeText)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(palette.muted)
                    }
                    if canCollapse {
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                _ = expandedCardIDs.remove(item.id)
                            }
                        } label: {
                            Image(systemName: "chevron.up")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(palette.muted)
                                .padding(.leading, 4)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if !richContent.isEmpty {
                    MobileMarkdownView(markdown: richContent, palette: palette, collapsible: true) { _ in
                        viewModel.showToast(l10n.t("detail.copied"))
                    }
                }

                if let b64 = item.imageBase64 {
                    Button {
                        lightboxImageBase64 = b64
                    } label: {
                        ZStack(alignment: .bottomTrailing) {
                            Base64ThumbnailView(base64: b64, contentMode: .fill)
                                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                                .background(palette.recessed)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(palette.border, lineWidth: 0.75)
                                )
                            Text(l10n.t("detail.zoom_in"))
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .padding(6)
                        }
                    }
                    .buttonStyle(.plain)
                }

                if let evidence = item.evidence, !evidence.isEmpty {
                    let isExpanded = expandedEntryID == item.id
                    VStack(alignment: .leading, spacing: 6) {
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                expandedEntryID = isExpanded ? nil : item.id
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(l10n.t(isExpanded ? "workspace.hide" : "workspace.evidence"))
                                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                    .font(.caption2.weight(.semibold))
                            }
                            .font(.caption.weight(.medium))
                            .foregroundStyle(palette.muted)
                            .frame(minHeight: 28)
                        }
                        .buttonStyle(.plain)

                        if isExpanded {
                            Text(evidence)
                                .textSelection(.enabled)
                                .font(.footnote)
                                .foregroundStyle(palette.muted)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                                .background(palette.recessed, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                }

                Rectangle().fill(palette.border).frame(height: 0.6)

                HStack(spacing: 8) {
                    if !richContent.isEmpty {
                        Button {
                            UIPasteboard.general.string = richContent
                            viewModel.showToast(l10n.t("detail.copied"))
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(palette.muted)
                                .frame(width: 34, height: 34)
                                .background(palette.recessed, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(l10n.t("btn.copy"))
                    }

                    if isUnread && viewModel.allowControl && viewModel.follows != nil {
                        Button {
                            viewModel.markEntryRead(pin.id, entryID: item.id)
                        } label: {
                            Label(l10n.t("detail.mark_read"), systemImage: "checkmark")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.ink)
                                .padding(.horizontal, 10)
                                .frame(minHeight: 34)
                                .background(palette.recessed, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer(minLength: 4)

                    if isUnread || isSelected {
                        Button {
                            viewModel.openWatchedPinRemote(pin, entryID: item.id)
                        } label: {
                            Label(
                                l10n.t("detail.handle_action") + " · " + pin.appName,
                                systemImage: "arrow.up.right.square"
                            )
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.ctaInk)
                            .lineLimit(1)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 36)
                            .background(palette.ctaStart, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button {
                            viewModel.openWatchedPinRemote(pin, entryID: item.id)
                        } label: {
                            Label(l10n.t("detail.enter_remote_short"), systemImage: "arrow.up.right.square")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.azure)
                                .lineLimit(1)
                                .padding(.horizontal, 10)
                                .frame(minHeight: 34)
                                .background(palette.azureSoft, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(14)
            .background(palette.surface, in: shape)
            .overlay(alignment: .leading) {
                if isUnread || isSelected {
                    Rectangle()
                        .fill(isCrit ? palette.vermilion : palette.azure)
                        .frame(width: 3)
                }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(borderColor, lineWidth: (isUnread || isSelected) ? 1 : 0.8))
            .shadow(color: palette.isDark ? .clear : Color.black.opacity(0.03), radius: 4, y: 1.5)
        }
    }

    private func statusBadgePill(tag: String, tone: TimelineStatusTone, palette: DingPinMobilePalette) -> some View {
        let pair: (Color, Color) = switch tone {
        case .success: (palette.emeraldSoft, palette.emerald)
        case .warning: (palette.amberSoft, palette.amber)
        case .error: (palette.vermilionSoft, palette.vermilion)
        case .neutral: (palette.recessed, palette.muted)
        }
        return Text(tag)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(pair.1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(pair.0, in: Capsule())
    }

    private func repeatBadgePill(count: Int, palette: DingPinMobilePalette) -> some View {
        Text(l10n.f("detail.repeat_badge", count))
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(palette.muted)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(palette.recessed, in: Capsule())
    }

    private func isWaitingStatus(_ text: String) -> Bool {
        if viewModel.hostScreenLocked { return true }
        let lower = text.lowercased()
        return ["等待", "恢复", "锁", "waiting", "recover", "lock"].contains { lower.contains($0) }
    }

    private func unreadEntryIDs(bot: BotLive?, ruleState: DingPinWatchRuleState?, formatted: [FormattedTimelineEntry]) -> Set<String> {
        var ids = Set(bot?.pending.map(\.id) ?? [])
        for item in ruleState?.timelineItems ?? [] where item.unread == true {
            ids.insert(item.id)
        }
        for entry in formatted where entry.isUnread {
            ids.insert(entry.id)
        }
        return ids
    }
}

private struct IdentifiedString: Identifiable {
    let id = UUID()
    let value: String
}
