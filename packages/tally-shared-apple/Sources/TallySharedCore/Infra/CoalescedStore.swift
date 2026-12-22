import Foundation

/// Atomic JSON persistence store that coalesces writes into infrequent batches
/// (180–300s by default) so idle sessions perform zero SSD writes.
public final class CoalescedStore<Value: Codable & Sendable>: @unchecked Sendable {
    public let fileURL: URL
    public let coalesceInterval: TimeInterval

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "app.tally.coalesced-store", qos: .utility)
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    private var pendingValue: Value?
    private var pendingWorkItem: DispatchWorkItem?
    private var isDirty = false
    private var _flushCount = 0

    public init(fileURL: URL, coalesceInterval: TimeInterval = 180.0) {
        self.fileURL = fileURL
        self.coalesceInterval = max(0.01, coalesceInterval)
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        self.encoder = enc
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec
    }

    public var hasPendingWrite: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isDirty
    }

    public var flushCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _flushCount
    }

    public func load() -> Value? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? decoder.decode(Value.self, from: data)
    }

    public func scheduleSave(_ value: Value) {
        lock.lock()
        pendingValue = value
        isDirty = true
        pendingWorkItem?.cancel()

        let workItem = DispatchWorkItem { [weak self] in
            _ = try? self?.flushNow()
        }
        pendingWorkItem = workItem
        let delay = coalesceInterval
        lock.unlock()

        queue.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    public func cancelPending() {
        lock.lock()
        pendingWorkItem?.cancel()
        pendingWorkItem = nil
        pendingValue = nil
        isDirty = false
        lock.unlock()
    }

    @discardableResult
    public func flushNow() throws -> Bool {
        lock.lock()
        guard isDirty, let valueToWrite = pendingValue else {
            lock.unlock()
            return false
        }
        pendingWorkItem?.cancel()
        pendingWorkItem = nil
        pendingValue = nil
        isDirty = false
        lock.unlock()

        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try encoder.encode(valueToWrite)
        try data.write(to: fileURL, options: .atomic)

        lock.lock()
        _flushCount += 1
        lock.unlock()
        return true
    }

    public static func defaultStateFileURL(appName: String = "Tally") -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent(appName, isDirectory: true)
            .appendingPathComponent("state.json", isDirectory: false)
    }
}
