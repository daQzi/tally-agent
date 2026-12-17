import ApplicationServices
import CoreFoundation
import Foundation

private final class AXWindowObserverCallbackBox: @unchecked Sendable {
    nonisolated(unsafe) weak var owner: AXWindowObserver?

    init(owner: AXWindowObserver) {
        self.owner = owner
    }
}

private func dingpinAXWindowObserverCallback(
    _ observer: AXObserver,
    _ element: AXUIElement,
    _ notification: CFString,
    _ refcon: UnsafeMutableRawPointer?
) {
    guard let refcon else { return }
    let box = Unmanaged<AXWindowObserverCallbackBox>.fromOpaque(refcon).takeUnretainedValue()
    Task { @MainActor in
        box.owner?.scheduleDebouncedHint()
    }
}

/// Event-driven Accessibility window observer subscribing to create/destroy/move/resize/focus/minimize/hide
/// events on observed shared app PIDs, firing a debounced callback so polling can relax to 3s fallback cadence.
@MainActor
final class AXWindowObserver {
    private static let observedNotifications: [String] = [
        kAXWindowCreatedNotification,
        kAXUIElementDestroyedNotification,
        kAXWindowMovedNotification,
        kAXWindowResizedNotification,
        kAXFocusedWindowChangedNotification,
        kAXWindowMiniaturizedNotification,
        kAXWindowDeminiaturizedNotification,
        kAXApplicationHiddenNotification,
        kAXApplicationShownNotification
    ]

    private struct ObservedProcess {
        let observer: AXObserver
        let appElement: AXUIElement
        let box: AXWindowObserverCallbackBox
    }

    var onTopologyHint: (@MainActor () -> Void)?

    private var observed: [pid_t: ObservedProcess] = [:]
    private var debounceTask: Task<Void, Never>?

    func updateObservedPIDs(_ pids: Set<pid_t>) {
        guard AXIsProcessTrusted() else {
            if !observed.isEmpty {
                stopAll()
            }
            return
        }

        let removedPIDs = observed.keys.filter { !pids.contains($0) }
        for pid in removedPIDs {
            detach(pid: pid)
        }

        for pid in pids where pid > 1 && observed[pid] == nil {
            attach(pid: pid)
        }
    }

    func stopAll() {
        debounceTask?.cancel()
        debounceTask = nil
        for pid in Array(observed.keys) {
            detach(pid: pid)
        }
    }

    fileprivate func scheduleDebouncedHint() {
        debounceTask?.cancel()
        debounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled, let self else { return }
            self.onTopologyHint?()
        }
    }

    private func attach(pid: pid_t) {
        var observerRef: AXObserver?
        let err = AXObserverCreate(pid, dingpinAXWindowObserverCallback, &observerRef)
        guard err == .success, let observerRef else { return }

        let appElement = AXUIElementCreateApplication(pid)
        let box = AXWindowObserverCallbackBox(owner: self)
        let refcon = Unmanaged.passUnretained(box).toOpaque()

        for notif in Self.observedNotifications {
            _ = AXObserverAddNotification(observerRef, appElement, notif as CFString, refcon)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observerRef), .defaultMode)
        observed[pid] = ObservedProcess(observer: observerRef, appElement: appElement, box: box)
    }

    private func detach(pid: pid_t) {
        guard let proc = observed.removeValue(forKey: pid) else { return }
        for notif in Self.observedNotifications {
            _ = AXObserverRemoveNotification(proc.observer, proc.appElement, notif as CFString)
        }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(proc.observer), .defaultMode)
    }
}
