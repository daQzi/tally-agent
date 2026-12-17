import Foundation

/// Bounded per-pin ring buffer retaining the newest `maxCount` Auto-Snap entries (default 5).
public struct AutoSnapRingBuffer: Sendable, Equatable {
    public let maxCount: Int
    public private(set) var entries: [AutoSnapEntry] = []

    public init(maxCount: Int = 5, initialEntries: [AutoSnapEntry] = []) {
        self.maxCount = max(1, maxCount)
        self.entries = Array(initialEntries.sorted(by: { $0.capturedAt > $1.capturedAt }).prefix(self.maxCount))
    }

    /// Inserts `entry` at index 0 and returns any evicted oldest entries for disk cleanup.
    @discardableResult
    public mutating func append(_ entry: AutoSnapEntry) -> [AutoSnapEntry] {
        entries.insert(entry, at: 0)
        guard entries.count > maxCount else { return [] }
        let evicted = Array(entries[maxCount...])
        entries = Array(entries.prefix(maxCount))
        return evicted
    }

    @discardableResult
    public mutating func clear() -> [AutoSnapEntry] {
        let removed = entries
        entries.removeAll()
        return removed
    }
}
