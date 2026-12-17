import Foundation

/// Non-destructively migrates persisted user data (`state.json`, SQLite FTS database,
/// Auto-Snaps, and downloaded ONNX runtimes/models) from legacy Application Support
/// directories into `Tally` on first launch after upgrading.
public enum LegacyDataMigrator {
    private static let legacyFolderName = "FloatLens"
    private static let currentFolderName = "Tally"
    private static let itemsToMigrate = [
        "state.json",
        "knowledge.sqlite",
        "knowledge.sqlite-wal",
        "knowledge.sqlite-shm",
        "AutoSnaps",
        "LocalONNX"
    ]

    /// Copies missing persisted items from `<appSupport>/FloatLens` to `<appSupport>/Tally`.
    /// Existing files in `<appSupport>/Tally` are never overwritten.
    @discardableResult
    public static func migrateApplicationSupportIfNeeded(appSupportBaseURL: URL? = nil) -> [String] {
        let fm = FileManager.default
        let base = appSupportBaseURL
            ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)

        let legacyDir = base.appendingPathComponent(legacyFolderName, isDirectory: true)
        let currentDir = base.appendingPathComponent(currentFolderName, isDirectory: true)

        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: legacyDir.path, isDirectory: &isDir), isDir.boolValue else {
            return []
        }

        do {
            try fm.createDirectory(at: currentDir, withIntermediateDirectories: true)
        } catch {
            return []
        }

        var migrated: [String] = []
        for item in itemsToMigrate {
            let src = legacyDir.appendingPathComponent(item)
            let dst = currentDir.appendingPathComponent(item)
            guard fm.fileExists(atPath: src.path), !fm.fileExists(atPath: dst.path) else {
                continue
            }
            if (try? fm.copyItem(at: src, to: dst)) != nil {
                migrated.append(item)
            }
        }
        return migrated
    }
}
