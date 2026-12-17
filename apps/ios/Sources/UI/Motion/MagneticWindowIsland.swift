import SwiftUI

#if os(iOS)
import UIKit

private typealias Reel = BrushedReelTokens

struct MagneticWindowIsland: View {
    @Bindable var viewModel: MobileSessionViewModel
    let remote: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var selectedID: String?
    @State private var motion = MagneticIslandMotion()
    @State private var interaction = 0
    @GestureState private var pressed = false
    @State private var selectionFeedback = UISelectionFeedbackGenerator()
    private let l10n = L10nStore.shared
    private var metal: Reel.Palette { scheme == .dark ? Reel.dark : Reel.light }
    private var pins: [CompanionPinSummary] {
        let bundle = viewModel.activeAdaptState.bundleId
        return viewModel.watchedPins.filter { pin in
            pin.isFullDesktop != true && (!remote || (!bundle.isEmpty && pin.bundleID.caseInsensitiveCompare(bundle) == .orderedSame))
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let items = pins
            let center = size.height * 0.56
            let count = min(5, items.count, max(1, Int(size.height / Reel.islandSpacing) - 1))
            let listTop = size.height < 500 ? 66.0 : max(76.0, 128 - proxy.safeAreaInsets.top)
            if !items.isEmpty {
                ZStack(alignment: .topLeading) {
                    if motion.handleAlpha > 0 {
                        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduced)) { tick in
                            let pulse = reduced ? 0 : sin(tick.date.timeIntervalSinceReferenceDate * 3.4)
                            Capsule().fill(metal.ink.opacity(0.55 + 0.14 * pulse))
                                .frame(width: 5, height: 46 + 5 * pulse)
                                .overlay(Capsule().stroke(metal.readout.opacity(0.65)))
                                .shadow(color: metal.ink.opacity(0.28), radius: 3)
                        }
                        .position(x: size.width - 5.5, y: center).opacity(motion.handleAlpha)
                        .allowsHitTesting(false).accessibilityHidden(true)
                    }
                    if motion.visible {
                        let profile = motion.profile(size)
                        let shape = IslandContour(profile: profile)
                        shape.fill(metal.strip)
                            .overlay(shape.stroke(LinearGradient(colors: [.clear, .white.opacity(0.34), metal.sleeve.opacity(0.3), .clear],
                                                               startPoint: .top, endPoint: .bottom), lineWidth: 1.2))
                            .shadow(color: .black.opacity(0.22 * (1 - motion.headerAlpha)), radius: 8, x: -6, y: 8)
                            .allowsHitTesting(false)
                        if motion.sheet > 0.02 {
                            windowList(items: items, listTop: listTop)
                                .clipShape(shape).allowsHitTesting(motion.expanded && motion.fly == 1)
                                .accessibilityAddTraits(.isModal).accessibilityHidden(!motion.expanded)
                        }
                        if motion.fly < 1 {
                            ForEach(Array(items.prefix(count).enumerated()), id: \.element.id) { index, pin in
                                floatingIcon(pin, index: index, size: size, listTop: listTop)
                            }.allowsHitTesting(false).accessibilityHidden(true)
                        }
                        if !motion.ripples.isEmpty {
                            lightLayer(size: size).allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    if !motion.expanded {
                        Color.clear.frame(width: 60, height: 84).contentShape(Rectangle())
                            .gesture(gesture(size: size, items: items, count: count))
                            .position(x: size.width - 30, y: center)
                            .accessibilityElement().accessibilityLabel(l10n.t("ws.switch_window"))
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction {
                                motion.center = center; motion.count = count; motion.reduced = reduced
                                openList()
                            }
                    } else if motion.fly < 1 {
                        Color.clear.contentShape(Rectangle()).onTapGesture(perform: close)
                    }
                }
                .frame(width: size.width, height: size.height).clipped().coordinateSpace(name: "windowIsland")
                .background {
                    TimelineView(.animation(paused: reduced || motion.atRest)) { tick in
                        Color.clear.onChange(of: tick.date) { old, new in
                            if !motion.atRest { motion.advance(new.timeIntervalSince(old)) }
                        }
                    }.allowsHitTesting(false)
                }
                .onChange(of: pressed) { _, held in if !held && motion.dragging { close() } }
                .onChange(of: reduced) { _, value in motion.reduced = value; motion.advance(0) }
                .onChange(of: size) { _, _ in reset() }
                .onChange(of: items.map(\.id)) { _, _ in reset() }
                .onDisappear(perform: reset)
                .task(id: interaction) {
                    guard motion.expanded, !UIAccessibility.isVoiceOverRunning else { return }
                    do { try await Task.sleep(for: .seconds(Double(Reel.islandIdleSeconds))) }
                    catch { return }
                    close()
                }
            }
        }
    }

    private func lightLayer(size: CGSize) -> some View {
        Canvas { context, _ in
            for ripple in motion.ripples {
                let u = motion.rippleProgress(ripple.time)
                let r = 16 + 34 * (1 - pow(1 - u, 3))
                let rect = CGRect(x: ripple.point.x - r, y: ripple.point.y - r, width: 2 * r, height: 2 * r)
                context.stroke(Path(ellipseIn: rect), with: .color(.white.opacity(0.5 * (1 - u))), lineWidth: 2)
            }
        }.frame(width: size.width, height: size.height)
    }

    @ViewBuilder private func floatingIcon(_ pin: CompanionPinSummary, index: Int, size: CGSize, listTop: CGFloat) -> some View {
        let selected = selectedID == pin.id
        let icon = motion.icon(index, selected: selected, size: size, listTop: listTop)
        if selected && motion.labelAlpha > 0 {
            let right = min(size.width - motion.profile(size).width(at: icon.y), icon.x - 19 * icon.scale) - 12
            Text(pin.title.isEmpty ? pin.appName : pin.title).font(.system(size: 14, weight: .medium))
                .lineLimit(1).padding(.horizontal, 13).frame(height: 34).background(metal.strip, in: Capsule())
                .foregroundStyle(metal.readout).frame(width: max(0, right - 6), alignment: .trailing)
                .offset(x: 6 + (1 - motion.labelAlpha) * 16, y: icon.y - 17).opacity(motion.labelAlpha)
        }
        badge(pin).overlay(Circle().stroke(.white.opacity(icon.ring * 0.95), lineWidth: 1.4).padding(-3))
            .shadow(color: metal.readout.opacity(icon.ring * motion.light * 0.6), radius: 6)
            .scaleEffect(icon.scale).position(x: icon.x, y: icon.y).opacity(icon.opacity)
    }

    private func badge(_ pin: CompanionPinSummary) -> some View {
        Base64AppIconBadge(base64: pin.iconBase64, fallbackName: pin.appName, size: 30, palette: .dark)
            .frame(width: 38, height: 38).background(ReelKnob())
            .overlay(alignment: .topTrailing) {
                if (pin.unreadAlertCount ?? 0) > 0 {
                    Image(systemName: "bell.circle.fill").foregroundStyle(metal.readout, metal.strip)
                }
            }
    }

    private func windowList(items: [CompanionPinSummary], listTop: CGFloat) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(l10n.t("ws.switch_window")).font(.system(size: 23, weight: .light))
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 16, weight: .medium))
                        .frame(width: 44, height: 44).background(metal.stripRaised, in: Circle())
                        .opacity(motion.closeAlpha)
                }.accessibilityLabel(l10n.t("btn.close"))
            }
            .padding(.horizontal, 26).frame(height: 56).padding(.bottom, 6)
            .frame(height: listTop, alignment: .bottom).opacity(motion.headerAlpha)
            .offset(x: (1 - motion.headerAlpha) * 30)
            ScrollView {
                LazyVStack(spacing: Reel.islandRowGap) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, pin in
                        let selected = pin.id == selectedID
                        let alpha = motion.rowAlpha(index)
                        Button {
                            guard let target = pins.first(where: { $0.id == pin.id }) else { return }
                            close()
                            if remote { viewModel.openWatchedPinRemote(target) }
                            else { viewModel.openPinDetail(target.id) }
                        } label: {
                            HStack(spacing: 11) {
                                badge(pin).opacity(index < motion.count && motion.fly < 1 ? 0 : 1)
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 5) {
                                        Text(pin.appName).font(.headline).lineLimit(1)
                                        if pin.isWatching == true { Image(systemName: "eye").accessibilityLabel(l10n.t("home.watching_on")) }
                                        if pin.isListening == true { Image(systemName: "waveform").accessibilityLabel(l10n.t("home.listening_on")) }
                                    }.font(.caption)
                                    Text(pin.title.isEmpty ? pin.stateLabel : pin.title).font(.caption)
                                        .foregroundStyle(metal.readout.opacity(0.75)).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                if let image = viewModel.pinThumbnails[pin.id]?.imageBase64 {
                                    Base64ThumbnailView(base64: image).frame(width: 60, height: 38).clipped().clipShape(RoundedRectangle(cornerRadius: 5))
                                }
                                Image(systemName: selected ? "checkmark.circle.fill" : "chevron.right")
                                    .scaleEffect(selected ? motion.checkScale : 1).opacity(selected ? motion.checkAlpha : 0.65)
                            }
                            .padding(.horizontal, 13).frame(minHeight: Reel.islandRowHeight)
                            .background(.white.opacity(0.085 + (selected ? 0.075 * motion.highlight : 0)), in: RoundedRectangle(cornerRadius: 18))
                            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(metal.sleeve.opacity(selected ? motion.highlight * 0.9 : 0), lineWidth: 1.6))
                        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                            .offset(x: (1 - alpha) * 46).opacity(alpha)
                    }
                }.padding(.horizontal, 26).padding(.bottom, 22)
            }
            .simultaneousGesture(DragGesture().onChanged { _ in interaction += 1 })
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(metal.strip).foregroundStyle(metal.readout).accessibilityAction(.escape, close)
    }

    private func gesture(size: CGSize, items: [CompanionPinSummary], count: Int) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("windowIsland"))
            .updating($pressed) { _, value, _ in value = true }
            .onChanged { value in
                let point = value.location
                if !motion.dragging {
                    motion.center = size.height < 460 ? size.height / 2 : min(size.height - 230, max(230, point.y))
                    motion.count = count
                    motion.dragging = true
                    motion.reduced = reduced
                    if reduced { motion.advance(0) }
                    motion.ripple(at: point)
                    selectionFeedback.prepare()
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
                motion.contact = point
                let index = motion.nearest(point.y)
                if items.indices.contains(index), items[index].id != selectedID {
                    if selectedID != nil { selectionFeedback.selectionChanged() }
                    selectedID = items[index].id
                }
            }
            .onEnded { value in
                guard motion.dragging else { return }
                if value.location.x <= size.width - Reel.islandReleaseDistance { close() }
                else { motion.ripple(at: value.location); openList() }
            }
    }

    private func openList() {
        if selectedID == nil { selectedID = viewModel.selectedPinDetailID ?? pins.first?.id }
        motion.dragging = false
        motion.expanded = true
        if reduced { motion.advance(0) }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        interaction += 1
    }

    private func close() {
        motion.dragging = false
        motion.expanded = false
        if reduced { motion.advance(0) }
        selectedID = nil
        interaction += 1
    }

    private func reset() {
        close()
        motion = MagneticIslandMotion()
    }
}

private struct IslandContour: Shape {
    let profile: MagneticIslandMotion.Profile

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard profile.depth > 0.3 else { return path }
        let end = min(rect.height + 20, profile.center + profile.halfHeight)
        var y = max(-20, profile.center - profile.halfHeight)
        path.move(to: CGPoint(x: rect.width + 6, y: y))
        while y < end {
            path.addLine(to: CGPoint(x: rect.width - profile.width(at: y), y: y))
            y += profile.halfHeight > 420 ? 3 : 1
        }
        path.addLine(to: CGPoint(x: rect.width - profile.width(at: end), y: end))
        path.addLine(to: CGPoint(x: rect.width + 6, y: end))
        path.closeSubpath()
        return path
    }
}
#endif
