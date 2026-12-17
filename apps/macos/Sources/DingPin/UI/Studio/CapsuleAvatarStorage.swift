import AppKit
import DingPinCore
import Foundation
import ImageIO
import UniformTypeIdentifiers

@MainActor
final class CapsuleAvatarStorage {
    static let shared = CapsuleAvatarStorage()

    struct LoadedAvatar {
        let frames: [NSImage]
        let durations: [TimeInterval]
        var isAnimated: Bool { frames.count > 1 }
    }

    private var cache: [String: LoadedAvatar] = [:]
    private let maxCachedEntries = 16

    private var directoryURL: URL {
        CoalescedStore<PersistedAppState>.defaultStateFileURL()
            .deletingLastPathComponent()
            .appendingPathComponent("CapsuleAvatars", isDirectory: true)
    }

    func importImage(from sourceURL: URL) throws -> String {
        let accessing = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessing { sourceURL.stopAccessingSecurityScopedResource() } }

        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)

        let attrs = try fileManager.attributesOfItem(atPath: sourceURL.path)
        let fileSize = (attrs[.size] as? NSNumber)?.intValue ?? 0
        guard fileSize > 0, fileSize <= 8 * 1024 * 1024 else {
            throw NSError(domain: "CapsuleAvatarStorage", code: 1, userInfo: [NSLocalizedDescriptionKey: "图片大小需在 8 MB 以内"])
        }

        guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) else {
            throw NSError(domain: "CapsuleAvatarStorage", code: 2, userInfo: [NSLocalizedDescriptionKey: "无法读取所选图片文件"])
        }

        let count = CGImageSourceGetCount(source)
        guard count > 0 else {
            throw NSError(domain: "CapsuleAvatarStorage", code: 3, userInfo: [NSLocalizedDescriptionKey: "图片不包含有效画面"])
        }

        let sourceType = CGImageSourceGetType(source) as String? ?? ""
        let isAnimatedGIF = count > 1 && (sourceType == UTType.gif.identifier || sourceURL.pathExtension.lowercased() == "gif")

        if isAnimatedGIF && fileSize <= 4 * 1024 * 1024 {
            let filename = UUID().uuidString + ".gif"
            let destination = directoryURL.appendingPathComponent(filename)
            try fileManager.copyItem(at: sourceURL, to: destination)
            cache.removeValue(forKey: filename)
            return filename
        }

        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 96,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw NSError(domain: "CapsuleAvatarStorage", code: 4, userInfo: [NSLocalizedDescriptionKey: "图片解码失败"])
        }

        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "CapsuleAvatarStorage", code: 5, userInfo: [NSLocalizedDescriptionKey: "图片转换失败"])
        }

        let filename = UUID().uuidString + ".png"
        let destination = directoryURL.appendingPathComponent(filename)
        try pngData.write(to: destination, options: .atomic)
        cache.removeValue(forKey: filename)
        return filename
    }

    func loadAvatar(filename: String?) -> LoadedAvatar? {
        guard let filename = filename?.trimmingCharacters(in: .whitespacesAndNewlines), !filename.isEmpty else {
            return nil
        }
        if let cached = cache[filename] {
            return cached
        }

        let url = directoryURL.appendingPathComponent(filename)
        guard FileManager.default.fileExists(atPath: url.path),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }

        let total = min(24, CGImageSourceGetCount(source))
        guard total > 0 else { return nil }

        var frames: [NSImage] = []
        var durations: [TimeInterval] = []
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 96,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]

        for idx in 0..<total {
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, idx, thumbOptions as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(source, idx, nil) else {
                continue
            }
            let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            frames.append(nsImage)
            durations.append(frameDuration(source: source, index: idx))
        }

        guard !frames.isEmpty else { return nil }
        let loaded = LoadedAvatar(frames: frames, durations: durations)
        if cache.count >= maxCachedEntries, let firstKey = cache.keys.first {
            cache.removeValue(forKey: firstKey)
        }
        cache[filename] = loaded
        return loaded
    }

    func deleteAvatar(filename: String?) {
        guard let filename = filename?.trimmingCharacters(in: .whitespacesAndNewlines), !filename.isEmpty else {
            return
        }
        cache.removeValue(forKey: filename)
        let url = directoryURL.appendingPathComponent(filename)
        try? FileManager.default.removeItem(at: url)
    }

    private func frameDuration(source: CGImageSource, index: Int) -> TimeInterval {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let gifProps = props[kCGImagePropertyGIFDictionary] as? [CFString: Any] else {
            return 0.1
        }
        let raw = (gifProps[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
            ?? (gifProps[kCGImagePropertyGIFDelayTime] as? Double)
            ?? 0.1
        return max(0.04, raw)
    }
}
