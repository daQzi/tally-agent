import AppKit
import CoreImage
import CoreVideo
import DingPinCore
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Persists bounded Auto-Snap JPEG captures + OCR metadata per pin (`maxSnapshotsPerPin = 5`),
/// automatically deleting evicted files from disk.
public final class AutoSnapDiskStore: @unchecked Sendable {
    private let lock = NSLock()
    private let baseDirectory: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var buffersByPin: [UUID: AutoSnapRingBuffer] = [:]

    public init(baseDirectory: URL? = nil) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
            self.baseDirectory = appSupport
                .appendingPathComponent("Tally", isDirectory: true)
                .appendingPathComponent("AutoSnaps", isDirectory: true)
        }
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
    }

    public func snapshots(for pinID: UUID) -> [AutoSnapEntry] {
        lock.withLock {
            loadOrCreateBufferLocked(for: pinID).entries
        }
    }

    public func imageURL(for entry: AutoSnapEntry) -> URL {
        pinDirectory(for: entry.pinID).appendingPathComponent(entry.imageFilename, isDirectory: false)
    }

    @discardableResult
    public func saveSnapshot(
        for pinID: UUID,
        pixelBuffer: CVPixelBuffer,
        alert: WatchAlertEvent
    ) -> AutoSnapEntry? {
        saveSnapshot(for: pinID, alert: alert) { url in
            writeCompressedJPEG(pixelBuffer: pixelBuffer, to: url, maxWidth: 1280)
        }
    }

    func saveSnapshot(for pinID: UUID, jpeg: Data, alert: WatchAlertEvent) -> AutoSnapEntry? {
        saveSnapshot(for: pinID, alert: alert) { url in
            do { try jpeg.write(to: url, options: .atomic); return true } catch { return false }
        }
    }

    private func saveSnapshot(for pinID: UUID, alert: WatchAlertEvent, write: (URL) -> Bool) -> AutoSnapEntry? {
        let pinDir = pinDirectory(for: pinID)
        try? FileManager.default.createDirectory(at: pinDir, withIntermediateDirectories: true)

        let snapID = UUID()
        let filename = "\(snapID.uuidString).jpg"
        let destURL = pinDir.appendingPathComponent(filename, isDirectory: false)

        guard write(destURL) else {
            DiagnosticLogger.capture.warning("Failed to encode Auto-Snap JPEG for pin \(pinID)")
            return nil
        }

        let entry = AutoSnapEntry(
            id: snapID,
            pinID: pinID,
            ruleKind: alert.ruleKind,
            severity: alert.severity,
            headline: alert.headline,
            ocrExcerpt: alert.ocrExcerpt,
            imageFilename: filename,
            capturedAt: alert.triggeredAt
        )

        let evicted = lock.withLock { () -> [AutoSnapEntry] in
            var buffer = loadOrCreateBufferLocked(for: pinID)
            let removed = buffer.append(entry)
            buffersByPin[pinID] = buffer
            saveIndexLocked(buffer.entries, for: pinID)
            return removed
        }

        for old in evicted {
            let oldURL = pinDir.appendingPathComponent(old.imageFilename, isDirectory: false)
            try? FileManager.default.removeItem(at: oldURL)
        }

        return entry
    }

    public func clearSnapshots(for pinID: UUID) {
        let removed = lock.withLock { () -> [AutoSnapEntry] in
            var buffer = loadOrCreateBufferLocked(for: pinID)
            let cleared = buffer.clear()
            buffersByPin[pinID] = buffer
            return cleared
        }
        let pinDir = pinDirectory(for: pinID)
        for entry in removed {
            try? FileManager.default.removeItem(at: pinDir.appendingPathComponent(entry.imageFilename))
        }
        try? FileManager.default.removeItem(at: pinDir.appendingPathComponent("index.json"))
    }

    public func removePinStorage(for pinID: UUID) {
        _ = lock.withLock {
            buffersByPin.removeValue(forKey: pinID)
        }
        try? FileManager.default.removeItem(at: pinDirectory(for: pinID))
    }

    private func pinDirectory(for pinID: UUID) -> URL {
        baseDirectory.appendingPathComponent(pinID.uuidString, isDirectory: true)
    }

    private func loadOrCreateBufferLocked(for pinID: UUID) -> AutoSnapRingBuffer {
        if let cached = buffersByPin[pinID] {
            return cached
        }
        let indexURL = pinDirectory(for: pinID).appendingPathComponent("index.json", isDirectory: false)
        let entries: [AutoSnapEntry]
        if let data = try? Data(contentsOf: indexURL),
           let decoded = try? decoder.decode([AutoSnapEntry].self, from: data) {
            entries = decoded
        } else {
            entries = []
        }
        let buffer = AutoSnapRingBuffer(maxCount: 5, initialEntries: entries)
        buffersByPin[pinID] = buffer
        return buffer
    }

    private func saveIndexLocked(_ entries: [AutoSnapEntry], for pinID: UUID) {
        let dir = pinDirectory(for: pinID)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let indexURL = dir.appendingPathComponent("index.json", isDirectory: false)
        if let data = try? encoder.encode(entries) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    private func writeCompressedJPEG(pixelBuffer: CVPixelBuffer, to destinationURL: URL, maxWidth: CGFloat) -> Bool {
        autoreleasepool {
            var ciImage = CIImage(cvPixelBuffer: pixelBuffer)
            let extent = ciImage.extent
            guard extent.width > 1, extent.height > 1 else { return false }

            if extent.width > maxWidth {
                let scale = maxWidth / extent.width
                ciImage = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            }

            guard let cgImage = SharedCIContext.shared.createCGImage(ciImage, from: ciImage.extent) else {
                return false
            }
            guard let dest = CGImageDestinationCreateWithURL(
                destinationURL as CFURL,
                UTType.jpeg.identifier as CFString,
                1,
                nil
            ) else {
                return false
            }
            let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.78]
            CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
            return CGImageDestinationFinalize(dest)
        }
    }
}
