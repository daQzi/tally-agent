import TallySharedUI
import AppKit
import DingPinCore
import SwiftUI

struct RemoteAccessNotice: Equatable {
    let device: String
    let target: String?
    let allowsControl: Bool

    var detail: String {
        guard let target else { return L10n.tr("remote.access.connected", default: "远程设备已连接") }
        return allowsControl
            ? L10n.format("remote.access.control", default: "正在控制「%@」", target)
            : L10n.format("remote.access.view", default: "正在查看「%@」", target)
    }
}

struct RemoteAccessBanner: View {
    let notices: [RemoteAccessNotice]
    let privacy: Bool
    let stop: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "display.and.arrow.down")
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(.white)
                .overlay(alignment: .topTrailing) {
                    Circle().fill(BrushedReelTokens.dark.signal)
                        .frame(width: 9, height: 9)
                        .overlay(Circle().stroke(Color(white: 0.1), lineWidth: 2))
                        .offset(x: 2, y: -2)
                }
            Group {
                if privacy {
                    Text(L10n.tr("remote.access.connected", default: "远程设备已连接"))
                        .font(.system(size: 14, weight: .semibold))
                } else if notices.count > 3 {
                    ScrollView { devices }.frame(height: 116)
                } else {
                    devices
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Button(action: stop) {
                Label(notices.count > 1 ? L10n.tr("remote.access.stop_all", default: "全部终止") : L10n.tr("remote.access.stop", default: "立即终止"),
                      systemImage: "stop.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .fixedSize()
                    .padding(.horizontal, 12).frame(height: 34)
                    .background(Color(red: 0.81, green: 0.16, blue: 0.11), in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        .padding(.leading, 15).padding(.trailing, 11).padding(.vertical, 10)
        .foregroundStyle(.white)
        .background(LinearGradient(colors: [Color(white: 0.18), Color(white: 0.09)], startPoint: .top, endPoint: .bottom),
                    in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.22)))
        .environment(\.colorScheme, .dark)
    }

    private var devices: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(notices.indices, id: \.self) { index in
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: notices[index].device).font(.system(size: 12)).foregroundStyle(.white.opacity(0.74))
                    Text(verbatim: notices[index].detail).font(.system(size: 14, weight: .semibold))
                }.lineLimit(1).truncationMode(.middle).accessibilityElement(children: .combine)
            }
        }
    }
}

/// Local safety control: never uses the remote app's main screen or takes keyboard focus.
@MainActor
final class RemoteAccessPanel: NSObject {
    private var panels: [CGDirectDisplayID: NSPanel] = [:]
    private var notices: [RemoteAccessNotice] = []
    private var privacy = false
    private var stop: (() -> Void)?

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(layoutPanels),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    func update(_ next: [RemoteAccessNotice], privacy: Bool, stop: @escaping () -> Void) {
        guard next != notices || privacy != self.privacy else { return }
        self.notices = next
        self.privacy = privacy
        self.stop = stop
        layoutPanels()
    }

    @objc private func layoutPanels() {
        var remaining = panels
        panels.removeAll()
        defer { remaining.values.forEach { $0.orderOut(nil) } }
        guard !notices.isEmpty, let stop else { return }
        for screen in NSScreen.screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  VirtualDisplayTopology.isPhysical(number.uint32Value) else { continue }
            let id = number.uint32Value
            let panel = remaining.removeValue(forKey: id) ?? makePanel()
            panels[id] = panel
            let bounds = screen.visibleFrame
            let width = min(366, bounds.width - 24)
            let view = RemoteAccessBanner(notices: notices, privacy: privacy, stop: stop).frame(width: width)
            let hosting = FirstMouseHostingView(rootView: view, sizingOptions: [.intrinsicContentSize])
            let height = max(54, hosting.intrinsicContentSize.height.rounded(.up))
            panel.contentView = hosting
            panel.setFrame(NSRect(x: bounds.maxX - width - 14, y: bounds.maxY - height - 14,
                                  width: width, height: height), display: true)
            panel.orderFrontRegardless()
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.isReleasedWhenClosed = false
        panel.sharingType = .none
        panel.hasShadow = true
        return panel
    }
}
