import CoreGraphics
import CoreMedia
import Foundation
@preconcurrency import ScreenCaptureKit

public struct SharedWindowStreamToken: Hashable, Sendable {
    public let windowID: CGWindowID
    public let id: UUID

    public init(windowID: CGWindowID, id: UUID = UUID()) {
        self.windowID = windowID
        self.id = id
    }
}

public struct SharedWindowStreamDemand: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var fps: Int
    public var showsCursor: Bool
    public var useDisplayP3: Bool
    public var prefersBGRA: Bool
    public var ignoreShadows: Bool
    public var includeChildWindows: Bool

    public init(
        width: Int,
        height: Int,
        fps: Int,
        showsCursor: Bool = false,
        useDisplayP3: Bool = false,
        prefersBGRA: Bool = false,
        ignoreShadows: Bool = true,
        includeChildWindows: Bool = false
    ) {
        self.width = max(32, width)
        self.height = max(32, height)
        self.fps = max(1, min(120, fps))
        self.showsCursor = showsCursor
        self.useDisplayP3 = useDisplayP3
        self.prefersBGRA = prefersBGRA
        self.ignoreShadows = ignoreShadows
        self.includeChildWindows = includeChildWindows
    }
}

/// Ref-counted ScreenCaptureKit single-window multiplexer.
/// Shares a single underlying `SCStream` across all active Pin & Remote subscribers watching the same `CGWindowID`,
/// dynamically maintaining the union (max dimensions, max FPS, union cursor/color/format) across subscribers.
public final class SharedWindowStreamHub: @unchecked Sendable {
    public static let shared = SharedWindowStreamHub()

    private struct SendableSampleBuffer: @unchecked Sendable {
        let value: CMSampleBuffer
    }

    private struct MergedSignature: Equatable {
        let width: Int
        let height: Int
        let fps: Int
        let showsCursor: Bool
        let useDisplayP3: Bool
        let prefersBGRA: Bool
        let ignoreShadows: Bool
        let includeChildWindows: Bool

        init(demands: [SharedWindowStreamDemand]) {
            self.width = demands.map(\.width).max() ?? 640
            self.height = demands.map(\.height).max() ?? 480
            self.fps = demands.map(\.fps).max() ?? 30
            self.showsCursor = demands.contains { $0.showsCursor }
            self.useDisplayP3 = demands.contains { $0.useDisplayP3 }
            self.prefersBGRA = demands.contains { $0.prefersBGRA }
            self.ignoreShadows = !demands.contains { !$0.ignoreShadows }
            self.includeChildWindows = demands.contains { $0.includeChildWindows }
        }

        func makeSCStreamConfiguration() -> SCStreamConfiguration {
            let config = SCStreamConfiguration()
            config.width = max(32, width & ~1)
            config.height = max(32, height & ~1)
            config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, fps)))
            config.pixelFormat = prefersBGRA
                ? kCVPixelFormatType_32BGRA
                : kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            config.colorSpaceName = useDisplayP3 ? CGColorSpace.displayP3 : CGColorSpace.sRGB
            if !prefersBGRA {
                config.colorMatrix = kCVImageBufferYCbCrMatrix_ITU_R_709_2
            }
            config.scalesToFit = true
            config.preservesAspectRatio = true
            config.showsCursor = showsCursor
            // A low-rate preview needs fewer IOSurfaces. A fast subscriber restores the full queue.
            config.queueDepth = fps <= 5 ? 3 : 6
            config.ignoreShadowsSingleWindow = ignoreShadows
            config.ignoreGlobalClipSingleWindow = true
            if #available(macOS 14.0, *) {
                config.captureResolution = .best
                config.ignoreShadowsDisplay = ignoreShadows
                config.ignoreGlobalClipDisplay = true
                config.shouldBeOpaque = true
                config.presenterOverlayPrivacyAlertSetting = .never
            }
            if #available(macOS 14.2, *) {
                config.includeChildWindows = includeChildWindows
            }
            return config
        }
    }

    private struct Subscriber {
        let id: UUID
        var demand: SharedWindowStreamDemand
        let onSample: @Sendable (CMSampleBuffer) -> Void
        let onError: @Sendable (Error) -> Void
    }

    private final class Entry: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
        let windowID: CGWindowID
        let filter: SCContentFilter
        let sampleQueue: DispatchQueue
        let lock = NSLock()

        var stream: SCStream?
        var subscribers: [UUID: Subscriber] = [:]
        var lastAppliedSignature: MergedSignature?
        var startTask: Task<Void, Error>?
        var isUpdatingConfig = false
        var pendingReconfigure = false
        var isTornDown = false
        var generation: UInt64 = 0

        weak var hub: SharedWindowStreamHub?

        init(windowID: CGWindowID, filter: SCContentFilter, hub: SharedWindowStreamHub) {
            self.windowID = windowID
            self.filter = filter
            self.hub = hub
            self.sampleQueue = DispatchQueue(
                label: "app.tally.sharedhub.\(windowID)",
                qos: .userInteractive
            )
            super.init()
        }

        func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
            guard type == .screen else { return }
            let wrapped = SendableSampleBuffer(value: sampleBuffer)
            let targets: [@Sendable (CMSampleBuffer) -> Void] = lock.withLock {
                guard !isTornDown, self.stream === stream else { return [] }
                return subscribers.values.map(\.onSample)
            }
            for cb in targets {
                cb(wrapped.value)
            }
        }

        func stream(_ stream: SCStream, didStopWithError error: any Error) {
            let callbacks: [@Sendable (Error) -> Void] = lock.withLock {
                guard self.stream === stream else { return [] }
                self.stream = nil
                isTornDown = true
                let list = subscribers.values.map(\.onError)
                subscribers.removeAll()
                return list
            }
            hub?.removeEntryIfMatches(windowID: windowID, entry: self)
            for cb in callbacks {
                cb(error)
            }
        }

        func currentMergedSignatureLocked() -> MergedSignature? {
            guard !subscribers.isEmpty else { return nil }
            return MergedSignature(demands: Array(subscribers.values.map(\.demand)))
        }

        func scheduleConfigurationSyncLocked() {
            guard let activeStream = stream,
                  let desired = currentMergedSignatureLocked(),
                  desired != lastAppliedSignature else {
                return
            }
            if isUpdatingConfig {
                pendingReconfigure = true
                return
            }
            isUpdatingConfig = true
            pendingReconfigure = false
            lastAppliedSignature = desired
            let cfg = desired.makeSCStreamConfiguration()

            Task { [weak self] in
                guard let self else { return }
                try? await activeStream.updateConfiguration(cfg)
                self.lock.withLock {
                    self.isUpdatingConfig = false
                    let shouldFlush = self.pendingReconfigure && !self.isTornDown && self.stream === activeStream
                    self.pendingReconfigure = false
                    if shouldFlush {
                        self.scheduleConfigurationSyncLocked()
                    }
                }
            }
        }
    }

    private let hubLock = NSLock()
    private var entries: [CGWindowID: Entry] = [:]

    private init() {}

    public var activeStreamCount: Int {
        hubLock.withLock { entries.count }
    }

    public func subscribe(
        windowID: CGWindowID,
        filter: SCContentFilter,
        demand: SharedWindowStreamDemand,
        onSample: @escaping @Sendable (CMSampleBuffer) -> Void,
        onError: @escaping @Sendable (Error) -> Void = { _ in }
    ) async throws -> SharedWindowStreamToken {
        let token = SharedWindowStreamToken(windowID: windowID)
        let sub = Subscriber(id: token.id, demand: demand, onSample: onSample, onError: onError)

        let setupAction: (entry: Entry, startTask: Task<Void, Error>) = hubLock.withLock {
            let entry: Entry
            if let existing = entries[windowID], !existing.isTornDown {
                entry = existing
            } else {
                let created = Entry(windowID: windowID, filter: filter, hub: self)
                entries[windowID] = created
                entry = created
            }

            return entry.lock.withLock {
                entry.subscribers[sub.id] = sub
                if entry.stream != nil {
                    entry.scheduleConfigurationSyncLocked()
                    let readyTask = Task<Void, Error> { }
                    return (entry, readyTask)
                }
                if let inFlight = entry.startTask {
                    return (entry, inFlight)
                }

                let gen = entry.generation
                let initialSig = entry.currentMergedSignatureLocked() ?? MergedSignature(demands: [demand])
                entry.lastAppliedSignature = initialSig
                let config = initialSig.makeSCStreamConfiguration()
                let filterCopy = entry.filter

                let task = Task<Void, Error> { [weak self, weak entry] in
                    guard let entry else { return }
                    let newStream = SCStream(filter: filterCopy, configuration: config, delegate: entry)
                    try newStream.addStreamOutput(entry, type: .screen, sampleHandlerQueue: entry.sampleQueue)
                    try await newStream.startCapture()

                    let shouldStopImmediately: Bool = entry.lock.withLock {
                        if entry.isTornDown || entry.generation != gen || entry.subscribers.isEmpty {
                            return true
                        }
                        entry.stream = newStream
                        entry.startTask = nil
                        entry.scheduleConfigurationSyncLocked()
                        return false
                    }
                    if shouldStopImmediately {
                        try? await newStream.stopCapture()
                        self?.removeEntryIfMatches(windowID: windowID, entry: entry)
                    }
                }
                entry.startTask = task
                return (entry, task)
            }
        }

        do {
            try await setupAction.startTask.value
            return token
        } catch {
            await unsubscribe(token)
            throw error
        }
    }

    public func updateDemand(_ demand: SharedWindowStreamDemand, for token: SharedWindowStreamToken) {
        let entry: Entry? = hubLock.withLock { entries[token.windowID] }
        guard let entry else { return }
        entry.lock.withLock {
            guard !entry.isTornDown, var sub = entry.subscribers[token.id] else { return }
            guard sub.demand != demand else { return }
            sub.demand = demand
            entry.subscribers[token.id] = sub
            entry.scheduleConfigurationSyncLocked()
        }
    }

    public func unsubscribe(_ token: SharedWindowStreamToken) async {
        let entry: Entry? = hubLock.withLock { entries[token.windowID] }
        guard let entry else { return }

        enum StopAction {
            case none
            case stopStream(SCStream)
            case cancelInFlightStart(Task<Void, Error>)
        }

        let action: StopAction = entry.lock.withLock {
            entry.subscribers.removeValue(forKey: token.id)
            if entry.subscribers.isEmpty {
                entry.isTornDown = true
                entry.generation &+= 1
                entry.lastAppliedSignature = nil
                if let active = entry.stream {
                    entry.stream = nil
                    return .stopStream(active)
                }
                if let inFlight = entry.startTask {
                    entry.startTask = nil
                    return .cancelInFlightStart(inFlight)
                }
                return .none
            }
            if entry.stream != nil {
                entry.scheduleConfigurationSyncLocked()
            }
            return .none
        }

        switch action {
        case .none:
            let stillEmpty = entry.lock.withLock { entry.subscribers.isEmpty && entry.stream == nil && entry.startTask == nil }
            if stillEmpty {
                removeEntryIfMatches(windowID: token.windowID, entry: entry)
            }
        case .stopStream(let stream):
            removeEntryIfMatches(windowID: token.windowID, entry: entry)
            try? await stream.stopCapture()
        case .cancelInFlightStart(let task):
            removeEntryIfMatches(windowID: token.windowID, entry: entry)
            task.cancel()
            _ = try? await task.value
        }
    }

    private func removeEntryIfMatches(windowID: CGWindowID, entry: Entry) {
        hubLock.withLock {
            if entries[windowID] === entry {
                entries.removeValue(forKey: windowID)
            }
        }
    }
}
