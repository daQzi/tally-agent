import AppKit
import ApplicationServices
import CoreGraphics
import DingPinCore
import Foundation

/// Tracks macOS application MRU activation order, enumerates running regular apps and their windows
/// (including minimized, fullscreen, and inactive-Space windows), scans installed `/Applications` for
/// remote cold launch, and executes lifecycle actions (`LAUNCH_OR_ACTIVATE`, `NEW_WINDOW`, `CLOSE_WINDOW`,
/// `QUIT_APP`, `FORCE_QUIT_APP`).
@MainActor
final class HostAppLibraryCatalog {
    struct InstalledAppEntry {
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

    func buildAppList(
        includeInstalled: Bool,
        watchedFallbackApps: [(bundleID: String, name: String, pid: pid_t)] = [],
        zoomSummaryProvider: (String) -> (zoomable: Bool, steps: Int),
        iconProvider: (String, Int32?) -> String?
    ) -> [RemoteAppSummary] {
        let myPID = ProcessInfo.processInfo.processIdentifier
        let inventory = SelectableAppWindows()

        var results: [RemoteAppSummary] = []
        var seenBundles: Set<String> = []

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
            results.append(RemoteAppSummary(
                bundle_id: bid,
                name: appName,
                pid: UInt32(max(0, pid)),
                window_count: UInt32(briefs.count),
                icon_png_b64: iconProvider(bid, pid),
                is_installed_only: false,
                mru_rank: UInt32(idx),
                windows: briefs,
                english_name: englishName,
                cannot_quit: bid == "com.apple.finder",
                zoom_steps: Int32(z.steps),
                is_zoomable: z.zoomable
            ))
        }

        // Preserve any actively watched non-regular pin targets
        for fallback in watchedFallbackApps {
            let low = fallback.bundleID.lowercased()
            guard !low.isEmpty, !RemoteRunningAppFilter.isAppHelper(low), !seenBundles.contains(low) else { continue }
            seenBundles.insert(low)
            let briefs = inventory.windows(pid: fallback.pid, appName: fallback.name,
                                            isHidden: NSRunningApplication(processIdentifier: fallback.pid)?.isHidden ?? false)
            let z = zoomSummaryProvider(fallback.bundleID)
            results.append(RemoteAppSummary(
                bundle_id: fallback.bundleID,
                name: fallback.name,
                pid: UInt32(max(0, fallback.pid)),
                window_count: UInt32(briefs.count),
                icon_png_b64: iconProvider(fallback.bundleID, fallback.pid == 0 ? nil : fallback.pid),
                is_installed_only: false,
                mru_rank: UInt32(results.count),
                windows: briefs,
                english_name: fallback.name,
                cannot_quit: false,
                zoom_steps: Int32(z.steps),
                is_zoomable: z.zoomable
            ))
        }

        if includeInstalled {
            refreshInstalledAppsIfNeeded()
            for entry in installedCache {
                guard !seenBundles.contains(entry.bundleID.lowercased()) else { continue }
                seenBundles.insert(entry.bundleID.lowercased())
                let iconB64 = cachedInstalledIconBase64(bundleID: entry.bundleID, appURL: entry.url)
                let z = zoomSummaryProvider(entry.bundleID)
                results.append(RemoteAppSummary(
                    bundle_id: entry.bundleID,
                    name: entry.name,
                    pid: 0,
                    window_count: 0,
                    icon_png_b64: iconB64,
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
                  (running.bundleIdentifier ?? "pid.\(owner)").caseInsensitiveCompare(trimmedBundle) == .orderedSame,
                  let axWin = AXWindowLookup.allWindows(pid: owner).first(where: {
                      AXWindowLookup.windowID(of: $0) == windowID && AXWindowLookup.isStandardOrDialogWindow($0)
                  }) else { return (false, "window_not_found") }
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

        installedCache = collected.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    private func readAppBundleEntry(url: URL) -> InstalledAppEntry? {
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
        let enName = Self.englishBundleName(for: url, fallback: cleanName)
        return InstalledAppEntry(
            bundleID: bid,
            name: cleanName.isEmpty ? bid : cleanName,
            englishName: enName,
            url: url
        )
    }

    private func cachedInstalledIconBase64(bundleID: String, appURL: URL) -> String? {
        if let hit = installedIconCache[bundleID] {
            return hit
        }
        let image = NSWorkspace.shared.icon(forFile: appURL.path)
        let targetPx = 48
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: targetPx,
            pixelsHigh: targetPx,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ),
        let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
            return nil
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        image.draw(
            in: NSRect(x: 0, y: 0, width: targetPx, height: targetPx),
            from: .zero,
            operation: .copy,
            fraction: 1.0
        )
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else {
            return nil
        }
        let b64 = png.base64EncodedString()
        installedIconCache[bundleID] = b64
        return b64
    }

    private static func englishBundleName(for bundleURL: URL?, fallback: String) -> String {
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
