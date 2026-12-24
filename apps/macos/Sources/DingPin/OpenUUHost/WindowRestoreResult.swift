struct WindowRestoreResult {
    private(set) var restored: Set<UInt32> = []
    var pending: Set<UInt32> = []
    var ledgerUnavailable = false

    mutating func markRestored(_ id: UInt32) {
        pending.remove(id)
        restored.insert(id)
    }

    func merging(_ other: Self) -> Self {
        let pending = pending.union(other.pending)
        return Self(restored: restored.union(other.restored).subtracting(pending), pending: pending,
                    ledgerUnavailable: ledgerUnavailable || other.ledgerUnavailable)
    }
}
