import Foundation

/// 内存环形回放帧记录（720p 有损压缩 JPEG，`60s × 1fps` 上限 ~6 MB，零写盘）
public struct ReplayFrameEntry: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let capturedAt: Date
    public let jpegData: Data
    public let width: Int
    public let height: Int

    public var byteCount: Int { jpegData.count }

    public init(
        id: UUID = UUID(),
        capturedAt: Date = Date(),
        jpegData: Data,
        width: Int,
        height: Int
    ) {
        self.id = id
        self.capturedAt = capturedAt
        self.jpegData = jpegData
        self.width = width
        self.height = height
    }
}

/// 线程安全有界内存环形帧缓冲区：默认最多保留最近 60 秒 / 6 MB，严格不落盘
public final class FrameReplayRingBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [ReplayFrameEntry] = []
    private var runningBytes: Int = 0
    private var lastSampledAt: Date?

    public let maxFrames: Int
    private var byteLimit: Int
    public var maxTotalBytes: Int { lock.withLock { byteLimit } }
    public let minSampleInterval: TimeInterval

    public init(
        maxFrames: Int = 60,
        maxTotalBytes: Int = 6 * 1024 * 1024,
        minSampleInterval: TimeInterval = 1.0
    ) {
        self.maxFrames = max(1, maxFrames)
        self.byteLimit = max(1, maxTotalBytes)
        self.minSampleInterval = max(0, minSampleInterval)
    }

    public func shouldSample(at date: Date = Date()) -> Bool {
        lock.withLock {
            guard let lastSampledAt else { return true }
            return date.timeIntervalSince(lastSampledAt) >= minSampleInterval
        }
    }

    public func setByteLimit(_ bytes: Int) {
        lock.withLock {
            byteLimit = max(1, bytes)
            trimLocked()
        }
    }

    @discardableResult
    public func append(_ frame: ReplayFrameEntry) -> Bool {
        lock.withLock {
            guard frame.byteCount <= byteLimit else { return false }
            frames.append(frame)
            runningBytes += frame.byteCount
            lastSampledAt = frame.capturedAt
            trimLocked()
            return true
        }
    }

    private func trimLocked() {
        while frames.count > maxFrames || runningBytes > byteLimit {
            runningBytes -= frames.removeFirst().byteCount
        }
        if frames.isEmpty { lastSampledAt = nil }
    }

    public func snapshotFrames() -> [ReplayFrameEntry] {
        lock.withLock { frames }
    }

    public func frameCount() -> Int {
        lock.withLock { frames.count }
    }

    public func totalBytes() -> Int {
        lock.withLock { runningBytes }
    }

    public func clear() {
        lock.withLock {
            frames.removeAll()
            runningBytes = 0
            lastSampledAt = nil
        }
    }
}
