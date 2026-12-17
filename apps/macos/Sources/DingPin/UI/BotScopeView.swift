import AppKit
import DingPinCore
import SwiftUI
@preconcurrency import ScreenCaptureKit

extension WindowIdentity {
    var botName: String { bundleID.lowercased() == "com.openai.codex" ? "Codex" : appName }
    var canFollow: Bool {
        PinSession.supportsBot(bundle: bundleID, app: appName, title: title)
    }
}

extension BotCenter {
    var proposed: BotProfile? {
        composition ?? BotTemplate.catalog.first { $0.id == BotTemplate.recommend(composeText) }.map(BotProfile.init)
    }
    func pickWindows(send: Bool) {
        guard let host else { return }
        guard host.hasScreenRecordingPermission() else {
            host.presentPermissionGuide(for: .pin) { [weak self] in
                guard let self, self.host?.hasScreenRecordingPermission() == true else { return }
                self.pickWindows(send: send)
            }
            return
        }
        message = ""; continueAfterPicking = send; choosingWindows = true
    }
    func review() {
        guard !sourceWindows.isEmpty else { pickWindows(send: true); return }
        guard let host, let profile = proposed else { return }
        if askOnly { confirmSnapshot = true; return }
        var pins: [PinSession] = []
        for window in sourceWindows {
            host.pinWindow(window, observationOnly: true)
            guard let pin = host.sessions.first(where: { $0.record.source.windowID == window.id && $0.record.source.bundleID == window.bundleID }), pin.botSelectable else {
                releaseUnused(); message = "窗口已变化，请重新选择。"; return
            }
            pins.append(pin)
        }
        edit(profile, pin: pins.first?.id, focus: composeText, pins: Set(pins.map(\.id)))
    }
}

/// Only window identities are needed while composing. Never attach every candidate to a capture stream.
struct BotScopeView: View {
    let host: AppState
    @State private var windows: [WindowIdentity] = []
    @State private var selected = Set<UInt32>()
    @State private var bundle = ""
    @State private var loading = true
    @State private var query = ""
    @State private var failure = ""
    @State private var profile: BotProfile
    private var center: BotCenter { host.bots }
    private var apps: [WindowIdentity] {
        var unique = Set<String>()
        return windows.filter { unique.insert($0.bundleID).inserted }
    }
    private var visibleApps: [WindowIdentity] {
        apps.filter { app in query.isEmpty || windows.contains { $0.bundleID == app.bundleID && ($0.botName + " " + $0.title).localizedCaseInsensitiveContains(query) } }
    }
    private func choose(_ id: String) {
        bundle = id
        let options = windows.filter { $0.bundleID == id }
        selected = options.count == 1 ? [options[0].id] : []
        if !center.askOnly && center.composition == nil && center.proposed?.templateID == "region",
           let app = options.first {
            let scene = BotTemplate.scenes(bundle: id, name: app.botName).first ?? "region"
            if let item = BotTemplate.catalog.first(where: { $0.id == scene }) { profile = BotProfile(item) }
        }
    }
    @ViewBuilder private func icon(_ app: WindowIdentity, size: CGFloat) -> some View {
        if let image = AppIconCache.shared.icon(pid: app.processID, bundleID: app.bundleID) {
            Image(nsImage: image).resizable().scaledToFit().frame(width: size, height: size)
        } else { Image(systemName: "macwindow").frame(width: size, height: size) }
    }
    private var picker: some View {
        HStack(alignment: .top, spacing: 0) {
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(visibleApps) { app in
                        Button { choose(app.bundleID) } label: {
                            HStack {
                                icon(app, size: 25); Text(app.botName).lineLimit(1); Spacer()
                                Text(String(windows.filter { $0.bundleID == app.bundleID }.count)).font(.caption).foregroundStyle(.secondary)
                            }.padding(7).background(bundle == app.bundleID ? Color.accentColor.opacity(0.16) : .clear, in: .rect(cornerRadius: 8)).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }.padding(6)
            }.frame(width: 196)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    ForEach(windows.filter { $0.bundleID == bundle }) { window in
                        let checked = selected.contains(window.id)
                        Button {
                            if checked { selected.remove(window.id) } else { selected.insert(window.id) }
                        } label: {
                            HStack(spacing: 10) {
                                icon(window, size: 22)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(window.title).lineLimit(2).multilineTextAlignment(.leading)
                                    Text(window.isOnScreen ? "可见窗口" : "后台窗口").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(); Image(systemName: checked ? "checkmark.circle.fill" : "circle").foregroundStyle(checked ? Color.accentColor : .secondary)
                            }.padding(10).background(checked ? Color.accentColor.opacity(0.09) : .clear, in: .rect(cornerRadius: 8)).contentShape(Rectangle())
                        }.buttonStyle(.plain).help(window.title)
                    }
                    if visibleApps.isEmpty { Text("没有匹配的窗口").foregroundStyle(.secondary) }
                }.padding(8)
            }
        }.background(.background, in: .rect(cornerRadius: 12)).frame(minHeight: 140)
    }
    init(host: AppState, profile: BotProfile) {
        self.host = host; _profile = State(initialValue: profile)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(center.askOnly ? "只看一次" : "选择关注范围").font(.title2)
            Text(center.askOnly ? "只读取选中窗口的当前画面，不启动持续关注。" : "选择一个应用，可同时关注它的多个窗口。")
                .foregroundStyle(.secondary)
            if loading { ProgressView() }
            else if windows.isEmpty { Text(failure.isEmpty ? "没有可用的应用窗口。请打开目标应用后再试。" : failure) }
            else {
                TextField("搜索应用或窗口", text: $query).textFieldStyle(.roundedBorder)
                    .onChange(of: query) {
                        if !visibleApps.contains(where: { $0.bundleID == bundle }) { choose(visibleApps.first?.bundleID ?? "") }
                    }
                picker
                if BotTemplate.isBrowser(bundle: bundle, name: "") {
                    Text("关注当前浏览器窗口，标题变化时中断。声音来自整个浏览器。").font(.caption).foregroundStyle(.secondary)
                }
                if !center.askOnly {
                    if let app = apps.first(where: { $0.bundleID == bundle }) {
                        let scenes = BotTemplate.scenes(bundle: bundle, name: app.botName)
                        if !scenes.isEmpty {
                            Picker("场景", selection: Binding(get: { profile.templateID }, set: { id in
                                if let item = BotTemplate.catalog.first(where: { $0.id == id }) { profile = BotProfile(item) }
                            })) {
                                ForEach(BotTemplate.catalog.filter { scenes.contains($0.id) || $0.id == profile.templateID }) { item in
                                    Text(item.name).tag(item.id)
                                }
                            }
                        }
                    }
                    Toggle("看所选窗口的画面", isOn: $profile.screen)
                    Toggle("听这个应用的声音", isOn: $profile.audio).disabled(profile.mode == "realtime")
                    if profile.audio {
                        Toggle("同时收录我的麦克风", isOn: $profile.mic)
                        Text("应用声音可能包含同一应用其他窗口的声音。 "+host.persisted.listenConfig.sttEngine.displayName).font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 0)
            HStack {
                Button("取消") { center.choosingWindows = false }
                Spacer()
                Button(center.continueAfterPicking ? "下一步" : "选好窗口") {
                    center.sourceWindows = windows.filter { $0.bundleID == bundle && selected.contains($0.id) }
                    if !center.askOnly {
                        if !profile.audio { profile.mic = false }
                        center.composition = profile
                    }
                    center.choosingWindows = false
                    if center.continueAfterPicking { center.review() }
                }.buttonStyle(.borderedProminent).disabled(selected.isEmpty || (!center.askOnly && !profile.screen && !profile.audio))
            }
        }.frame(maxWidth: 680).padding(.vertical, 12).frame(maxWidth: .infinity)
        .task {
            defer { loading = false }
            do {
                let snapshot = try await WindowDiscovery.fetchSelectableTargets()
                windows = snapshot.windows.filter(\.canFollow)
                let restored = windows.filter { win in center.sourceWindows.contains { $0.id == win.id && $0.processID == win.processID && $0.bundleID == win.bundleID } }
                let named = apps.first { center.composeText.localizedCaseInsensitiveContains($0.botName) }
                let suggested = apps.first { profile.apps.contains($0.bundleID) || profile.template?.apps.localizedCaseInsensitiveContains($0.botName) == true }
                choose((restored.first ?? named ?? suggested ?? windows.first)?.bundleID ?? "")
                if !restored.isEmpty { selected = Set(restored.map(\.id)) }
            } catch { failure = "读取应用列表失败，请检查屏幕录制权限。" }
        }
    }
}

extension BotDialogue {
    /// On-demand OCR uses the window filter directly; it never creates or resumes a BotRun.
    nonisolated static func readOnce(_ windows: [WindowIdentity]) async throws -> String {
        guard let first = windows.first, let template = BotTemplate.catalog.first(where: { $0.id == "region" }) else {
            throw CocoaError(.fileReadUnknown)
        }
        let snapshot = try await WindowDiscovery.fetchSelectableTargets(bundleID: first.bundleID)
        var lines: [String] = []
        for window in windows {
            try Task.checkCancellation()
            guard window.bundleID == first.bundleID, let target = snapshot.windows.first(where: { $0.id == window.id && $0.processID == window.processID }),
                  target.canFollow, (!BotTemplate.isBrowser(bundle: target.bundleID, name: target.appName) || target.title == window.title), let raw = snapshot.rawWindowsByID[window.id] else { throw CocoaError(.fileReadNoPermission) }
            let config = SCStreamConfiguration()
            let scale = min(2, 2400 / max(target.frame.width, target.frame.height))
            config.width = Int(target.frame.width * scale); config.height = Int(target.frame.height * scale)
            config.pixelFormat = kCVPixelFormatType_32BGRA; config.showsCursor = false
            let sample = try await SCScreenshotManager.captureSampleBuffer(contentFilter: SCContentFilter(desktopIndependentWindow: raw), configuration: config)
            guard let pixel = sample.imageBuffer, let frame = try BotFrame.read(pixel, profile: BotProfile(template), previous: nil),
                  !SensitivePrivacyGuard.isSensitiveWindow(bundleID: target.bundleID, appName: target.appName, windowTitle: target.title, ocrExcerpt: frame.text)
            else { throw CocoaError(.fileReadNoPermission) }
            if BotTemplate.isBrowser(bundle: target.bundleID, name: target.appName),
               !WindowDiscovery.matchesTitle(window.title, window: window.id, pid: window.processID) {
                throw CocoaError(.fileReadNoPermission)
            }
            lines.append(target.title + "：" + (frame.text.isEmpty ? "未识别到文字" : String(frame.text.prefix(6000 / windows.count))))
        }
        return lines.joined(separator: "\n")
    }
}
