import AppKit
import ApplicationServices
import DingPinCore

/// One WindowServer snapshot per picker/list refresh. Keep capture and reconnect lookups unfiltered.
struct SelectableAppWindows {
    private struct Candidate {
        let id: CGWindowID
        let layer: Int
        let bounds: CGRect
        let title: String
        let onScreen: Bool
        let alpha: Double
    }

    private let spaces = CGSWindowSpaceInspector.currentSpaceSnapshot()
    private let trusted = AXIsProcessTrusted()
    private var byPID: [pid_t: [Candidate]] = [:]

    init() {
        let list = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for info in list {
            guard let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pid > 0,
                  let id = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value, id != 0,
                  let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue, (0...25).contains(layer),
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict), bounds.width >= 200, bounds.height >= 180 else { continue }
            byPID[pid, default: []].append(Candidate(
                id: id, layer: layer, bounds: bounds, title: (info[kCGWindowName as String] as? String) ?? "",
                onScreen: (info[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? false,
                alpha: (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            ))
        }
    }

    func windows(pid: pid_t, appName: String, isHidden: Bool) -> [AppWindowBrief] {
        guard let candidates = byPID[pid] else { return [] }
        var elements: [CGWindowID: AXUIElement] = [:]
        if trusted {
            for element in AXWindowLookup.allWindows(pid: pid) {
                if let id = AXWindowLookup.windowID(of: element) { elements[id] = element }
            }
        }
        return candidates.compactMap { window in
            let element = elements[window.id]
            let canClose = trusted ? element.map { AXWindowLookup.enabledCloseButton(of: $0) != nil } ?? false : nil
            let minimized = element.map(AXWindowLookup.isMinimized) ?? false
            let spaceIDs = spaces.map { CGSWindowSpaceInspector.spaceIDs(for: window.id, connectionID: $0.connectionID) } ?? []
            let otherSpace = spaces?.isOnOtherSpace(spaceIDs) ?? false
            guard RemoteOverlayWindowFilter.isSelectableWindow(
                layer: window.layer, width: window.bounds.width, height: window.bounds.height, alpha: window.alpha,
                isOnScreen: window.onScreen, isOnOtherSpace: otherSpace,
                canClose: canClose, isMinimized: minimized, isAppHidden: isHidden
            ) else { return nil }
            let fullscreen = (element.map(AXWindowLookup.isFullScreen) ?? false) ||
                (spaces.map { !$0.fullScreenSpaceIDs.isDisjoint(with: spaceIDs) } ?? false)
            let title = element.flatMap(AXWindowLookup.title)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return AppWindowBrief(
                window_id: window.id, title: title.isEmpty ? (window.title.isEmpty ? appName : window.title) : title,
                is_minimized: minimized, is_fullscreen: fullscreen,
                location_hint: minimized ? "minimized" : (fullscreen ? "fullscreen" : (otherSpace ? "other_space" : ""))
            )
        }
    }
}
