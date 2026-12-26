import CoreGraphics
import Foundation
import IOKit

/// Preserves the user's monitor layout across changes made by either DingPin virtual display.
@MainActor
final class VirtualDisplayTopology {
    static let shared = VirtualDisplayTopology()

    private struct Display: Equatable {
        let id: CGDirectDisplayID
        let bounds: CGRect
        let mode: Int32?
        let physical: Bool
    }

    private struct Layout: Equatable {
        let main: CGDirectDisplayID
        let displays: [Display]

        init?() {
            main = CGMainDisplayID()
            guard let ids = VirtualDisplayTopology.onlineDisplays() else { return nil }
            displays = ids.sorted().map {
                Display(id: $0, bounds: CGDisplayBounds($0), mode: CGDisplayCopyDisplayMode($0)?.ioDisplayModeID,
                        physical: VirtualDisplayTopology.isPhysical($0))
            }
        }
    }

    private var before: Layout?
    private var expectedOnline: [CGDirectDisplayID: Bool] = [:]
    private var settleTask: Task<Void, Never>?

    func willChange() {
        if before == nil { before = Layout() }
        settleTask?.cancel()
    }

    @discardableResult
    func didChange(_ id: CGDirectDisplayID, online: Bool) -> Task<Void, Never> {
        if id != 0 { expectedOnline[id] = online }
        settleTask?.cancel()
        let task = Task { @MainActor in
            var previous: Layout?
            var stableSamples = 0
            for _ in 0..<60 {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled else { return }
                guard let layout = Layout(), self.expectedOnline.allSatisfy({ id, online in
                    layout.displays.contains(where: { $0.id == id && $0.mode != nil }) == online &&
                        (online || !layout.displays.contains(where: { $0.id == id }))
                }) else {
                    previous = nil
                    stableSamples = 0
                    continue
                }
                stableSamples = layout == previous ? stableSamples + 1 : 0
                previous = layout
                if stableSamples >= 3 {
                    if let before = self.before, Self.restore(before, after: layout) {
                        try? await Task.sleep(for: .milliseconds(150))
                        guard !Task.isCancelled else { return }
                    }
                    break
                }
            }
            self.before = nil
            self.expectedOnline.removeAll()
            self.settleTask = nil
        }
        settleTask = task
        return task
    }

    func waitForSettlement() async {
        while let task = settleTask, !Task.isCancelled { await task.value }
    }

    /// Places a newly created virtual display cleanly to the right of all physical displays so
    /// multi-display external monitors never shift or overlap (Snug v2.16.4).
    @discardableResult
    static func placeVirtualDisplaySafely(id: CGDirectDisplayID) -> Bool {
        guard id != 0, CGDisplayIsOnline(id) != 0, let ids = onlineDisplays() else { return false }
        let physicalBounds = ids.filter { $0 != id && isPhysical($0) }.map { CGDisplayBounds($0) }
        guard !physicalBounds.isEmpty else { return false }
        let rightmostMaxX = physicalBounds.map(\.maxX).max() ?? 0
        let current = CGDisplayBounds(id)
        let targetX = Int32(rightmostMaxX.rounded(.up))
        let targetY: Int32 = 0
        if abs(current.minX - CGFloat(targetX)) < 2 && abs(current.minY - CGFloat(targetY)) < 2 {
            return true
        }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return false }
        guard CGConfigureDisplayOrigin(config, id, targetX, targetY) == .success else {
            CGCancelDisplayConfiguration(config)
            return false
        }
        return CGCompleteDisplayConfiguration(config, .forSession) == .success
    }

    private static func restore(_ before: Layout, after: Layout) -> Bool {
        // Snug #88, 00681fde, and v2.16.4 multi-display protection:
        // Restore physical display origins even if macOS temporarily reassigned main display,
        // anchoring on the preserved main display or the first surviving physical monitor.
        let old = before.displays.filter(\.physical)
        let current = after.displays.filter(\.physical)
        guard old.count > 1, old.map(\.id) == current.map(\.id),
              current.allSatisfy({ CGDisplayIsInMirrorSet($0.id) == 0 }) else { return false }

        let anchorID: CGDirectDisplayID
        if before.main == after.main, old.contains(where: { $0.id == before.main }) {
            anchorID = before.main
        } else if let surviving = old.first(where: { o in current.contains(where: { $0.id == o.id }) }) {
            anchorID = surviving.id
        } else {
            return false
        }
        guard let anchor = old.first(where: { $0.id == anchorID }),
              let currentAnchor = current.first(where: { $0.id == anchorID }) else { return false }

        let delta = CGPoint(x: currentAnchor.bounds.minX - anchor.bounds.minX,
                            y: currentAnchor.bounds.minY - anchor.bounds.minY)
        var desired: [CGDirectDisplayID: CGRect] = [:]
        for (previous, present) in zip(old, current) {
            guard previous.mode != nil, previous.mode == present.mode,
                  previous.bounds.size == present.bounds.size else { return false }
            let target = previous.bounds.offsetBy(dx: delta.x, dy: delta.y)
            if target.origin != present.bounds.origin { desired[present.id] = target }
        }

        // A newly added display may legitimately occupy the old position. Keep that
        // display in place and apply only moves that can coexist.
        while let blocked = desired.keys.sorted().first(where: { id in
            guard let target = desired[id] else { return false }
            return after.displays.contains { other in
                guard other.id != id else { return false }
                let overlap = (desired[other.id] ?? other.bounds).intersection(target)
                return !overlap.isNull && overlap.width > 0 && overlap.height > 0
            }
        }) {
            desired.removeValue(forKey: blocked)
        }
        guard !desired.isEmpty else { return false }

        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return false }
        for (id, frame) in desired.sorted(by: { $0.key < $1.key }) {
            guard CGConfigureDisplayOrigin(config, id, Int32(frame.minX), Int32(frame.minY)) == .success else {
                CGCancelDisplayConfiguration(config)
                return false
            }
        }
        return CGCompleteDisplayConfiguration(config, .forSession) == .success
    }

    nonisolated static func isPhysical(_ id: CGDirectDisplayID) -> Bool {
        let vendor = CGDisplayVendorNumber(id)
        return vendor != 0xC4A3 && vendor != 0x4450
    }

    nonisolated static func onlineDisplays() -> [CGDirectDisplayID]? {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return nil }
        return Array(ids.prefix(Int(count)))
    }

    static func canRetire(_ id: CGDirectDisplayID) -> Bool {
        guard id != 0, CGDisplayIsOnline(id) != 0 else { return true }
        guard let ids = onlineDisplays() else { return false }
        if CGDisplayIsAsleep(id) != 0 || ids.allSatisfy({ CGDisplayIsAsleep($0) != 0 }) { return false }
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return true }
        defer { IOObjectRelease(root) }
        let lidClosed = IORegistryEntryCreateCFProperty(
            root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0
        )?.takeRetainedValue() as? Bool
        guard lidClosed == true, ids.contains(where: { CGDisplayIsBuiltin($0) != 0 }) else { return true }
        return !ids.contains { $0 != id && CGDisplayIsBuiltin($0) == 0 }
    }
}

/// A parked display stays online until WindowServer can remove it safely. Its manager
/// clears its active ID before parking so DingPin stops using it for capture or placement.
@MainActor
final class VirtualDisplayRetirement<Handle: AnyObject> {
    private var parked: (id: CGDirectDisplayID, handle: Handle)?
    private var retry: Task<Void, Never>?

    var parkedID: CGDirectDisplayID? { parked?.id }
    var onParkedStateChanged: (@MainActor () -> Void)?

    func reuse() -> (id: CGDirectDisplayID, handle: Handle)? {
        retry?.cancel()
        retry = nil
        let previous = parked
        parked = nil
        if previous != nil { onParkedStateChanged?() }
        return previous
    }

    func retireImmediately(invalidate: @escaping (Handle) -> Void) {
        retry?.cancel()
        retry = nil
        guard let current = parked else { return }
        parked = nil
        onParkedStateChanged?()
        let topology = VirtualDisplayTopology.shared
        topology.willChange()
        invalidate(current.handle)
        topology.didChange(current.id, online: false)
    }

    func retire(
        _ handle: Handle,
        id: CGDirectDisplayID,
        invalidate: @escaping (Handle) -> Void,
        afterRemoval: (@MainActor () async -> Void)? = nil
    ) {
        parked = (id, handle)
        onParkedStateChanged?()
        retry = Task { @MainActor [weak self] in
            while !VirtualDisplayTopology.canRetire(id) {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
            }
            guard !Task.isCancelled, let self, self.parked?.id == id else { return }
            let topology = VirtualDisplayTopology.shared
            topology.willChange()
            if let handle = self.parked?.handle { invalidate(handle) }
            self.parked = nil
            self.retry = nil
            self.onParkedStateChanged?()
            topology.didChange(id, online: false)
            await topology.waitForSettlement()
            await afterRemoval?()
        }
    }
}
