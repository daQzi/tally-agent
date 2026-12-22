import AppKit
import CoreGraphics
import DingPinCore
import Foundation
@preconcurrency import ScreenCaptureKit

/// Bounded async window thumbnail cache for the Visual Grid Window Picker (`maxConcurrency = 2`,
/// max `320×200` preview, explicit cancellation on picker dismissal).
@MainActor
public final class WindowThumbnailCache {
    public static let shared = WindowThumbnailCache()

    private let cache = NSCache<NSNumber, NSImage>()
    private var inFlightTasks: [UInt32: Task<NSImage?, Never>] = [:]
    private var activeWorkers = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private let maxConcurrency = 2

    public init() {
        cache.countLimit = 40
    }

    public func cachedThumbnail(for windowID: UInt32) -> NSImage? {
        cache.object(forKey: NSNumber(value: windowID))
    }

    public func requestThumbnail(
        for window: WindowIdentity,
        rawWindow: SCWindow?
    ) async -> NSImage? {
        if let hit = cachedThumbnail(for: window.windowID) {
            return hit
        }
        if let existing = inFlightTasks[window.windowID] {
            return await existing.value
        }

        guard let rawWindow else { return nil }
        let box = SendableSCWindowBox(window: rawWindow)
        let targetAspect = max(0.3, min(3.2, window.frame.height > 1 ? window.frame.width / window.frame.height : 1.6))

        let task = Task<NSImage?, Never> { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return nil }
            await self.acquirePermit()
            defer { self.releasePermit() }
            guard !Task.isCancelled else { return nil }

            let cgImage: CGImage? = await Task.detached(priority: .utility) {
                let config = SCStreamConfiguration()
                let maxW: CGFloat = 320
                let w = Int(maxW)
                let h = max(100, min(240, Int((maxW / targetAspect).rounded())))
                config.width = w
                config.height = h
                config.scalesToFit = true
                config.ignoreShadowsSingleWindow = true
                config.showsCursor = false

                let filter = SCContentFilter(desktopIndependentWindow: box.window)
                return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            }.value

            guard !Task.isCancelled else { return nil }
            self.inFlightTasks.removeValue(forKey: window.windowID)
            guard let cgImage else { return nil }
            let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            self.cache.setObject(image, forKey: NSNumber(value: window.windowID))
            return image
        }

        inFlightTasks[window.windowID] = task
        return await task.value
    }

    public func cancelAllPending() {
        for task in inFlightTasks.values {
            task.cancel()
        }
        inFlightTasks.removeAll()
        // Running captures still own their permits until ScreenCaptureKit returns.
        // Queued cancelled tasks yield each released permit without starting a capture.
    }

    private func acquirePermit() async {
        if activeWorkers < maxConcurrency {
            activeWorkers += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func releasePermit() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            activeWorkers = max(0, activeWorkers - 1)
        }
    }
}

private struct SendableSCWindowBox: @unchecked Sendable {
    let window: SCWindow
}
