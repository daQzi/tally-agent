import Foundation

/// A reported device name is a display hint, never a source of permissions.
public enum RemoteAccess {
    public static func deviceName(_ raw: String) -> String {
        var name = raw
        if name.hasPrefix("client connected: ") {
            name.removeFirst("client connected: ".count)
            // Both the LAN and relay transports append a parenthesized link description.
            if name.hasSuffix(")"), let suffix = name.range(of: " (", options: .backwards) {
                name.removeSubrange(suffix.lowerBound...)
            }
        }
        return String(name.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0)
        }.prefix(64)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Include every shared app. An entire desktop must never be presented as a single app.
    public static func targets(_ bundles: Set<String>, focused: String?, desktop: String) -> [String] {
        if bundles.contains(desktop) { return [desktop] }
        guard let focused, bundles.contains(focused) else { return bundles.sorted() }
        return [focused] + bundles.subtracting([focused]).sorted()
    }
}
