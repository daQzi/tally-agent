import AppKit
import ApplicationServices
import CoreGraphics
import DingPinCore
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Tracks macOS application MRU activation order, enumerates running regular apps and their windows
/// (including minimized, fullscreen, and inactive-Space windows), scans installed `/Applications` for
/// remote cold launch, and executes lifecycle actions (`LAUNCH_OR_ACTIVATE`, `NEW_WINDOW`, `CLOSE_WINDOW`,
/// `QUIT_APP`, `FORCE_QUIT_APP`).
@MainActor
final class HostAppLibraryCatalog {
    struct InstalledAppEntry: Sendable {
        let bundleID: String
        let name: String
        let englishName: String
        let url: URL
    }

    private var recentPIDs: [pid_t] = []
    private var installedCache: [InstalledAppEntry] = []
    private var lastInstalledScanAt: CFAbsoluteTime = 0
    private var installedIconCache: [String: String] = [:]
    private nonisolated(unsafe) var activationObserver: NSObjectProtocol?

    init() {
        if let front = NSWorkspace.shared.frontmostApplication {
            recentPIDs = [front.processIdentifier]
        }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let pid = app?.processIdentifier ?? 0
            guard pid > 0 else { return }
            Task { @MainActor [weak self] in
                self?.recordActivated(pid: pid)
            }
        }
    }

    deinit {
        if let obs = activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
    }

    private func recordActivated(pid: pid_t) {
        recentPIDs.removeAll { $0 == pid }
        recentPIDs.insert(pid, at: 0)
        if recentPIDs.count > 128 {
            recentPIDs.removeLast(recentPIDs.count - 128)
        }
    }

    func buildAppListAsync(
        includeInstalled: Bool,
        zoomSummaryProvider: (String) -> (zoomable: Bool, steps: Int),
        cachedRunningIconProvider: (String) -> String?,
        storeRunningIcon: (String, String) -> Void
    ) async -> [RemoteAppSummary] {
        let myPID = ProcessInfo.processInfo.processIdentifier
        let inventory = SelectableAppWindows()

        struct RunningDraft {
            let bundleID: String
            let name: String
            let englishName: String
            let pid: UInt32
            let mruRank: UInt32
            let briefs: [AppWindowBrief]
            let cannotQuit: Bool
            let zoomable: Bool
            let zoomSteps: Int32
            let cachedIcon: String?
            let bundlePath: String?
        }

        let runningApps = NSWorkspace.shared.runningApplications.filter { app in
            app.processIdentifier > 0 &&
            app.processIdentifier != myPID &&
            app.activationPolicy == .regular &&
            !RemoteRunningAppFilter.isAppHelper(app.bundleIdentifier ?? "") &&
            !app.isTerminated
        }

        let orderedApps = runningApps.sorted { a, b in
            let ia = recentPIDs.firstIndex(of: a.processIdentifier) ?? Int.max
            let ib = recentPIDs.firstIndex(of: b.processIdentifier) ?? Int.max
            if ia != ib { return ia < ib }
            return (a.localizedName ?? "") < (b.localizedName ?? "")
        }

        var drafts: [RunningDraft] = []
        var seenBundles: Set<String> = []
        var missingRunningIcons: [(bundleID: String, path: String)] = []

        for (idx, app) in orderedApps.enumerated() {
            let pid = app.processIdentifier
            let bid = (app.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
                $0.isEmpty ? nil : $0
            } ?? "pid.\(pid)"
            seenBundles.insert(bid.lowercased())

            let appName = bid.lowercased() == "com.openai.codex" ? "Codex" : (app.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
                $0.isEmpty ? nil : $0
            } ?? bid
            let englishName = Self.englishBundleName(for: app.bundleURL, fallback: appName)
            let briefs = inventory.windows(pid: pid, appName: appName, isHidden: app.isHidden)
            let z = zoomSummaryProvider(bid)
            let cachedIcon = cachedRunningIconProvider(bid)
            let bundlePath = app.bundleURL?.path
            if cachedIcon == nil, let bundlePath {
                missingRunningIcons.append((bundleID: bid, path: bundlePath))
            }

            drafts.append(RunningDraft(
                bundleID: bid,
                name: appName,
                englishName: englishName,
                pid: UInt32(max(0, pid)),
                mruRank: UInt32(idx),
                briefs: briefs,
                cannotQuit: bid == "com.apple.finder",
                zoomable: z.zoomable,
                zoomSteps: Int32(z.steps),
                cachedIcon: cachedIcon,
                bundlePath: bundlePath
            ))
        }

        let now = CFAbsoluteTimeGetCurrent()
        let needDiskScan = includeInstalled && (installedCache.isEmpty || (now - lastInstalledScanAt) >= 60)
        let currentInstalled = installedCache
        let existingInstalledIcons = installedIconCache
        let selfBundle = (Bundle.main.bundleIdentifier ?? "app.tally.desktop").lowercased()
        let missingRunningSnapshot = missingRunningIcons

        let bgResult: (
            scannedInstalled: [InstalledAppEntry]?,
            newRunningIcons: [String: String],
            newInstalledIcons: [String: String]
        ) = await Task.detached(priority: .utility) {
            var newRunning: [String: String] = [:]
            for item in missingRunningSnapshot {
                if let b64 = Self.encodeFileIconPNGBase64(path: item.path) {
                    newRunning[item.bundleID] = b64
                }
            }

            var scanned: [InstalledAppEntry]?
            let installedList: [InstalledAppEntry]
            if needDiskScan {
                let fresh = Self.scanInstalledApps(selfBundle: selfBundle)
                scanned = fresh
                installedList = fresh
            } else {
                installedList = currentInstalled
            }

            var newInstalled: [String: String] = [:]
            if includeInstalled {
                for entry in installedList where existingInstalledIcons[entry.bundleID] == nil {
                    if let b64 = Self.encodeFileIconPNGBase64(path: entry.url.path) {
                        newInstalled[entry.bundleID] = b64
                    }
                }
            }

            return (scanned, newRunning, newInstalled)
        }.value

        if let scanned = bgResult.scannedInstalled {
            installedCache = scanned
            lastInstalledScanAt = CFAbsoluteTimeGetCurrent()
        }
        for (bid, b64) in bgResult.newRunningIcons {
            storeRunningIcon(bid, b64)
        }
        for (bid, b64) in bgResult.newInstalledIcons {
            installedIconCache[bid] = b64
        }

        var results: [RemoteAppSummary] = []
        results.reserveCapacity(drafts.count + (includeInstalled ? installedCache.count : 0))

        for draft in drafts {
            results.append(RemoteAppSummary(
                bundle_id: draft.bundleID,
                name: draft.name,
                pid: draft.pid,
                window_count: UInt32(draft.briefs.count),
                icon_png_b64: draft.cachedIcon ?? bgResult.newRunningIcons[draft.bundleID],
                is_installed_only: false,
                mru_rank: draft.mruRank,
                windows: draft.briefs,
                english_name: draft.englishName,
                cannot_quit: draft.cannotQuit,
                zoom_steps: draft.zoomSteps,
                is_zoomable: draft.zoomable
            ))
        }

        if includeInstalled {
            for entry in installedCache {
                guard !seenBundles.contains(entry.bundleID.lowercased()) else { continue }
                seenBundles.insert(entry.bundleID.lowercased())
                let z = zoomSummaryProvider(entry.bundleID)
                results.append(RemoteAppSummary(
                    bundle_id: entry.bundleID,
                    name: entry.name,
                    pid: 0,
                    window_count: 0,
                    icon_png_b64: installedIconCache[entry.bundleID],
                    is_installed_only: true,
                    mru_rank: UInt32(results.count + 1000),
                    windows: [],
                    english_name: entry.englishName,
                    cannot_quit: false,
                    zoom_steps: Int32(z.steps),
                    is_zoomable: z.zoomable
                ))
            }
        }

        return results
    }

    func performAction(
        action: Int32,
        bundleID: String,
        pid: UInt32,
        windowID: UInt32
    ) async -> (ok: Bool, message: String) {
        let trimmedBundle = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        switch action {
        case 0: // LAUNCH_OR_ACTIVATE
            if let running = resolveRunningApp(bundleID: trimmedBundle, pid: pid) {
                if windowID == 0, let url = running.bundleURL, running.bundleIdentifier == trimmedBundle {
                    // Ask the application to reopen its main window, just like clicking its Dock icon.
                    do {
                        _ = try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
                        return (true, "reopened")
                    } catch { return (false, error.localizedDescription) }
                }
                if AXIsProcessTrusted() && windowID != 0,
                   let axWin = AXWindowLookup.find(pid: running.processIdentifier, windowID: CGWindowID(windowID), frame: nil) {
                    if AXWindowLookup.isMinimized(axWin) {
                        AXWindowLookup.unminimize(axWin)
                    }
                    AXWindowLookup.raise(axWin)
                }
                AXWindowLookup.activateProcess(running.processIdentifier, windowID: CGWindowID(windowID))
                return (true, "activated")
            }
            guard !trimmedBundle.isEmpty, let appURL = resolveInstalledAppURL(bundleID: trimmedBundle) else {
                return (false, "app_not_found")
            }
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            do {
                let launched = try await NSWorkspace.shared.openApplication(at: appURL, configuration: cfg)
                recordActivated(pid: launched.processIdentifier)
                return (true, "launched")
            } catch {
                return (false, error.localizedDescription)
            }

        case 1: // NEW_WINDOW
            if let running = resolveRunningApp(bundleID: trimmedBundle, pid: pid) {
                AXWindowLookup.activateProcess(running.processIdentifier)
                try? await Task.sleep(for: .milliseconds(90))
                if let src = CGEventSource(stateID: .hidSystemState),
                   let down = CGEvent(keyboardEventSource: src, virtualKey: 0x2D, keyDown: true), // kVK_ANSI_N
                   let up = CGEvent(keyboardEventSource: src, virtualKey: 0x2D, keyDown: false) {
                    down.flags = .maskCommand
                    up.flags = .maskCommand
                    down.postToPid(running.processIdentifier)
                    up.postToPid(running.processIdentifier)
                    return (true, "new_window")
                }
                return (false, "cgevent_failed")
            } else {
                return await performAction(action: 0, bundleID: trimmedBundle, pid: 0, windowID: 0)
            }

        case 2: // CLOSE_WINDOW
            guard windowID != 0, let owner = pid_t(exactly: pid), owner > 0, AXIsProcessTrusted(),
                  let running = NSRunningApplication(processIdentifier: owner), !running.isTerminated,
                  owner != ProcessInfo.processInfo.processIdentifier,
                  (running.bundleIdentifier ?? "pid.\(owner)").caseInsensitiveCompare(trimmedBundle) == .orderedSame else {
                return (false, "window_not_found")
            }
            let appWindows = AXWindowLookup.allWindows(pid: owner)
            guard let axWin = appWindows.first(where: {
                AXWindowLookup.windowID(of: $0) == windowID && AXWindowLookup.isStandardOrDialogWindow($0)
            }) else { return (false, "window_not_found") }

            // WeChat preview close safety (OpenUU 5ac2f587): closing a frameless/secondary image or video
            // preview via AXCloseButton can route to WeChat's main chat session or terminate the app.
            // Dismiss secondary WeChat windows with Esc first and verify disappearance before falling back.
            let isWeChat = trimmedBundle.lowercased().contains("com.tencent.xinwechat")
            if isWeChat {
                let winTitle = (AXWindowLookup.title(of: axWin) ?? "").lowercased()
                let isPrimaryMainChat = appWindows.count <= 1 || winTitle == "wechat" || winTitle == "微信"
                if !isPrimaryMainChat {
                    AXWindowLookup.raise(axWin)
                    if let src = CGEventSource(stateID: .hidSystemState),
                       let down = CGEvent(keyboardEventSource: src, virtualKey: 53, keyDown: true), // kVK_Escape
                       let up = CGEvent(keyboardEventSource: src, virtualKey: 53, keyDown: false) {
                        down.postToPid(owner)
                        up.postToPid(owner)
                        try? await Task.sleep(for: .milliseconds(160))
                        let stillOpen = AXWindowLookup.allWindows(pid: owner).contains {
                            AXWindowLookup.windowID(of: $0) == windowID
                        }
                        if !stillOpen {
                            return (true, "close_window_esc")
                        }
                    }
                }
            }
            return (AXWindowLookup.pressCloseButton(of: axWin), "close_window")

        case 3: // QUIT_APP
            guard trimmedBundle != "com.apple.finder",
                  let running = resolveRunningApp(bundleID: trimmedBundle, pid: pid) else {
                return (false, "cannot_quit")
            }
            return (running.terminate(), "quit")

        case 4: // FORCE_QUIT_APP
            guard trimmedBundle != "com.apple.finder",
                  let running = resolveRunningApp(bundleID: trimmedBundle, pid: pid) else {
                return (false, "cannot_force_quit")
            }
            return (running.forceTerminate(), "force_quit")

        default:
            return (false, "unknown_action")
        }
    }

    private func resolveRunningApp(bundleID: String, pid: UInt32) -> NSRunningApplication? {
        if pid != 0, let byPID = NSRunningApplication(processIdentifier: pid_t(pid)), !byPID.isTerminated {
            return byPID
        }
        if !bundleID.isEmpty {
            return NSWorkspace.shared.runningApplications.first {
                $0.bundleIdentifier == bundleID && !$0.isTerminated
            }
        }
        return nil
    }

    private func resolveInstalledAppURL(bundleID: String) -> URL? {
        if let direct = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return direct
        }
        refreshInstalledAppsIfNeeded()
        return installedCache.first(where: { $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame })?.url
    }

    func installedApplications() -> [InstalledAppEntry] {
        refreshInstalledAppsIfNeeded()
        return installedCache
    }

    private func refreshInstalledAppsIfNeeded() {
        let now = CFAbsoluteTimeGetCurrent()
        if !installedCache.isEmpty && (now - lastInstalledScanAt) < 60 {
            return
        }
        lastInstalledScanAt = now
        let selfBundle = (Bundle.main.bundleIdentifier ?? "app.tally.desktop").lowercased()
        installedCache = Self.scanInstalledApps(selfBundle: selfBundle)
    }

    private nonisolated static func scanInstalledApps(selfBundle: String) -> [InstalledAppEntry] {
        let dirs: [URL] = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        ]

        var collected: [InstalledAppEntry] = []
        var seenIDs: Set<String> = [selfBundle]
        let fm = FileManager.default

        for dir in dirs where fm.fileExists(atPath: dir.path) {
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            for item in items {
                if item.pathExtension.lowercased() == "app" {
                    if let entry = readAppBundleEntry(url: item),
                       seenIDs.insert(entry.bundleID.lowercased()).inserted {
                        collected.append(entry)
                    }
                } else {
                    let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                    if isDir, let subItems = try? fm.contentsOfDirectory(at: item, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                        for sub in subItems where sub.pathExtension.lowercased() == "app" {
                            if let entry = readAppBundleEntry(url: sub),
                               seenIDs.insert(entry.bundleID.lowercased()).inserted {
                                collected.append(entry)
                            }
                        }
                    }
                }
            }
        }

        return collected.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    private nonisolated static func readAppBundleEntry(url: URL) -> InstalledAppEntry? {
        guard let bundle = Bundle(url: url),
              let bid = bundle.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
              !bid.isEmpty, !RemoteRunningAppFilter.isAppHelper(bid) else {
            return nil
        }
        let info = bundle.localizedInfoDictionary ?? bundle.infoDictionary ?? [:]
        let rawName = (info["CFBundleDisplayName"] as? String)
            ?? (info["CFBundleName"] as? String)
            ?? url.deletingPathExtension().lastPathComponent
        let cleanName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let enName = englishBundleName(for: url, fallback: cleanName)
        return InstalledAppEntry(
            bundleID: bid,
            name: cleanName.isEmpty ? bid : cleanName,
            englishName: enName,
            url: url
        )
    }

    private nonisolated static func encodeFileIconPNGBase64(path: String) -> String? {
        let targetPx = 48
        let image = NSWorkspace.shared.icon(forFile: path)
        var rect = NSRect(x: 0, y: 0, width: targetPx, height: targetPx)
        guard let cgSource = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
            return nil
        }
        guard let ctx = CGContext(
            data: nil,
            width: targetPx,
            height: targetPx,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .medium
        ctx.draw(cgSource, in: CGRect(x: 0, y: 0, width: targetPx, height: targetPx))
        guard let scaled = ctx.makeImage() else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, scaled, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return (data as Data).base64EncodedString()
    }

    private nonisolated static func englishBundleName(for bundleURL: URL?, fallback: String) -> String {
        guard let url = bundleURL, let bundle = Bundle(url: url) else {
            return fallback
        }
        if let enPath = bundle.path(forResource: "InfoPlist", ofType: "strings", inDirectory: nil, forLocalization: "en"),
           let dict = NSDictionary(contentsOfFile: enPath) as? [String: Any],
           let enName = (dict["CFBundleDisplayName"] as? String) ?? (dict["CFBundleName"] as? String),
           !enName.isEmpty {
            return enName
        }
        if let rawInfo = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist")) as? [String: Any],
           let rawName = (rawInfo["CFBundleDisplayName"] as? String) ?? (rawInfo["CFBundleName"] as? String),
           !rawName.isEmpty {
            return rawName
        }
        return url.deletingPathExtension().lastPathComponent
    }
}
