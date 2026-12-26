import AppKit
import CoreGraphics
import Foundation

/// Drops files received from mobile into a target macOS window without clobbering the user's clipboard:
/// 1. Primary path: synthesizes a native AppKit `NSDraggingSession` onto the target window point
///    using a transient transparent borderless panel (zero touch to `NSPasteboard.general`).
/// 2. Fallback path: if the target app declines drag-and-drop (or accessibility is unavailable),
///    snapshots `NSPasteboard.general`, runs Cmd+V paste via `InputInjector`, and restores the
///    previous clipboard contents shortly after.
@MainActor
final class NativeFileDropService {
    private final class PasteboardSnapshot {
        let items: [[NSPasteboard.PasteboardType: Data]]

        init(pasteboard: NSPasteboard) {
            let captured: [[NSPasteboard.PasteboardType: Data]] = (pasteboard.pasteboardItems ?? []).compactMap { item in
                var map: [NSPasteboard.PasteboardType: Data] = [:]
                for type in item.types {
                    if let data = item.data(forType: type), data.count <= 4 * 1024 * 1024 {
                        map[type] = data
                    }
                }
                return map.isEmpty ? nil : map
            }
            self.items = captured
        }

        func restore(to pasteboard: NSPasteboard) {
            guard !items.isEmpty else { return }
            pasteboard.clearContents()
            let recreated: [NSPasteboardItem] = items.map { map in
                let pbItem = NSPasteboardItem()
                for (type, data) in map {
                    pbItem.setData(data, forType: type)
                }
                return pbItem
            }
            pasteboard.writeObjects(recreated)
        }
    }

    private final class DragSourceView: NSView, NSDraggingSource {
        var onEnded: ((NSDragOperation) -> Void)?

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .outsideApplication ? .copy : []
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            onEnded?(operation)
        }
    }

    private var inFlight = false

    func deliverFiles(
        _ urls: [URL],
        toWindowID windowID: UInt32,
        normalizedPoint: CGPoint? = nil,
        injector: InputInjector,
        clipboard: ClipboardSyncManager
    ) async -> Bool {
        guard !urls.isEmpty else { return false }
        if !inFlight,
           CGPreflightPostEventAccess(),
           let target = resolveTargetPoint(windowID: windowID, normalizedPoint: normalizedPoint) {
            inFlight = true
            let dropped = await performNativeDragDrop(urls: urls, targetCG: target)
            inFlight = false
            if dropped {
                return true
            }
        }

        // Clipboard-preserving Cmd+V fallback when an app refuses native drag sessions.
        let pb = NSPasteboard.general
        let snapshot = PasteboardSnapshot(pasteboard: pb)
        pb.clearContents()
        pb.writeObjects(urls as [NSURL])
        let expectedChangeCount = pb.changeCount
        clipboard.ignoreCurrentPasteboardChange(forFiles: urls)
        injector.pasteDroppedFiles(windowID: CGWindowID(windowID), fileURLs: urls)

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(700))
            // Only restore if the user / target app hasn't written something newer to the clipboard.
            if pb.changeCount == expectedChangeCount {
                snapshot.restore(to: pb)
                clipboard.ignoreCurrentPasteboardChange(forFiles: [])
            }
        }
        return true
    }

    private func resolveTargetPoint(windowID: UInt32, normalizedPoint: CGPoint?) -> CGPoint? {
        guard windowID != 0,
              let infoList = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(windowID)) as? [[String: Any]],
              let info = infoList.first,
              let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: boundsDict),
              frame.width >= 40, frame.height >= 40 else {
            return nil
        }
        let nx = normalizedPoint.map { max(0.05, min(0.95, $0.x)) } ?? 0.5
        let ny = normalizedPoint.map { max(0.05, min(0.95, $0.y)) } ?? 0.62
        return CGPoint(
            x: frame.minX + frame.width * nx,
            y: frame.minY + frame.height * ny
        )
    }

    private func performNativeDragDrop(urls: [URL], targetCG: CGPoint) async -> Bool {
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        guard primaryHeight > 0 else { return false }

        let startCG = CGPoint(x: max(12, targetCG.x - 28), y: max(12, targetCG.y - 14))
        let startNS = NSPoint(x: startCG.x, y: primaryHeight - startCG.y)

        let panel = NSPanel(
            contentRect: NSRect(x: startNS.x - 6, y: startNS.y - 6, width: 12, height: 12),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.ignoresMouseEvents = false

        let sourceView = DragSourceView(frame: NSRect(x: 0, y: 0, width: 12, height: 12))
        panel.contentView = sourceView
        panel.orderFrontRegardless()

        let draggingItems: [NSDraggingItem] = urls.map { url in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 24, height: 24)
            item.setDraggingFrame(NSRect(x: 0, y: 0, width: 24, height: 24), contents: icon)
            return item
        }

        let syntheticEvent = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: NSPoint(x: 6, y: 6),
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: panel.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1.0
        )

        guard let syntheticEvent else {
            panel.orderOut(nil)
            return false
        }

        return await withCheckedContinuation { continuation in
            var settled = false
            let finish: @MainActor (Bool) -> Void = { ok in
                guard !settled else { return }
                settled = true
                panel.orderOut(nil)
                continuation.resume(returning: ok)
            }

            sourceView.onEnded = { op in
                finish(!op.isEmpty)
            }

            _ = sourceView.beginDraggingSession(with: draggingItems, event: syntheticEvent, source: sourceView)

            // Drive the OS drag from startCG -> targetCG via HID events, then release.
            DispatchQueue.global(qos: .userInteractive).async {
                let steps = 6
                CGWarpMouseCursorPosition(startCG)
                CGAssociateMouseAndMouseCursorPosition(1)
                usleep(20_000)
                for step in 1...steps {
                    let t = CGFloat(step) / CGFloat(steps)
                    let pt = CGPoint(
                        x: startCG.x + (targetCG.x - startCG.x) * t,
                        y: startCG.y + (targetCG.y - startCG.y) * t
                    )
                    CGEvent(mouseEventSource: nil, mouseType: .leftMouseDragged, mouseCursorPosition: pt, mouseButton: .left)?
                        .post(tap: .cghidEventTap)
                    usleep(14_000)
                }
                usleep(45_000)
                CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: targetCG, mouseButton: .left)?
                    .post(tap: .cghidEventTap)
            }

            // Safety timeout so an unresponsive target app never hangs the task.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(1600))
                finish(false)
            }
        }
    }
}
