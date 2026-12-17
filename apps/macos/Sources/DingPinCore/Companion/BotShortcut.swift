import Foundation

/// Saving a recipe never grants access to a future window with the same title.
public struct BotShortcut: Codable, Identifiable, Sendable {
    public struct Source: Codable, Hashable, Sendable {
        public let window: UInt32
        public let pid: Int32
        public let launched: Date
        public init(window: UInt32, pid: Int32, launched: Date) {
            self.window = window; self.pid = pid; self.launched = launched
        }
    }
    public let bundle: String
    public let name: String
    public let profile: BotProfile
    public let sources: Set<Source>
    public let scope: String
    public var id: String { bundle + ":" + profile.templateID }

    public init(bundle: String, name: String, profile: BotProfile, sources: Set<Source>, scope: String) {
        self.bundle = bundle; self.name = name; self.profile = profile; self.sources = sources; self.scope = scope
    }

    /// Resolve the whole selection or request a new selection. No partial start or title matching.
    public func matches(_ windows: [WindowIdentity], launches: [Int32: Date], scope: String) -> [WindowIdentity]? {
        guard !sources.isEmpty, profile.ready, profile.apps.contains(bundle), !profile.mic, !profile.share, profile.documents.isEmpty,
              self.scope == scope, !scope.isEmpty else { return nil }
        let selected = windows.filter { window in
            guard window.bundleID == bundle, let launched = launches[window.processID] else { return false }
            return sources.contains(Source(window: window.id, pid: window.processID, launched: launched))
        }
        guard selected.count == sources.count, Set(selected.map(\.id)).count == sources.count else { return nil }
        return selected
    }
}

public struct BotExchange: Codable, Identifiable, Sendable {
    public let id: UUID
    public let question: String
    public let response: String
    public let model: String
    public var at: Date
    public init(question: String, response: String, model: String, at: Date = Date()) {
        id = UUID(); self.question = question; self.response = response; self.model = model; self.at = at
    }
}
