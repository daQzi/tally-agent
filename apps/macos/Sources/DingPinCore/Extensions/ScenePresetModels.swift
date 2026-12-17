import CoreGraphics
import Foundation

/// 一键场景剧本中的单张浮窗模板（保存源标识、归一化裁剪、屏上几何与盯屏哨兵规则）
public struct ScenePinTemplate: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var source: PinSourceSpec
    public var panelFrame: CGRect
    public var opacity: Double
    public var keepRendering: Bool
    public var cursorDodge: Bool
    public var privacyMask: PrivacyMaskStrip
    public var displayMode: PinDisplayMode
    public var watchConfig: WatchRuleConfig

    public init(
        id: UUID = UUID(),
        source: PinSourceSpec,
        panelFrame: CGRect,
        opacity: Double = 1.0,
        keepRendering: Bool = true,
        cursorDodge: Bool = false,
        privacyMask: PrivacyMaskStrip = PrivacyMaskStrip(),
        displayMode: PinDisplayMode = .canvas,
        watchConfig: WatchRuleConfig = WatchRuleConfig()
    ) {
        self.id = id
        self.source = source
        self.panelFrame = panelFrame
        self.opacity = opacity
        self.keepRendering = keepRendering
        self.cursorDodge = cursorDodge
        self.privacyMask = privacyMask
        self.displayMode = displayMode
        self.watchConfig = watchConfig
    }

    public init(from record: PinRecord) {
        self.id = record.id
        self.source = record.source
        self.panelFrame = record.panelFrame
        self.opacity = record.opacity
        self.keepRendering = record.keepRendering
        self.cursorDodge = record.cursorDodge
        self.privacyMask = record.privacyMask
        self.displayMode = record.displayMode
        self.watchConfig = record.watchConfig
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        source = try c.decode(PinSourceSpec.self, forKey: .source)
        panelFrame = try c.decode(CGRect.self, forKey: .panelFrame)
        opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? 1.0
        keepRendering = try c.decodeIfPresent(Bool.self, forKey: .keepRendering) ?? true
        cursorDodge = try c.decodeIfPresent(Bool.self, forKey: .cursorDodge) ?? false
        privacyMask = try c.decodeIfPresent(PrivacyMaskStrip.self, forKey: .privacyMask) ?? PrivacyMaskStrip()
        displayMode = try c.decodeIfPresent(PinDisplayMode.self, forKey: .displayMode) ?? .canvas
        watchConfig = try c.decodeIfPresent(WatchRuleConfig.self, forKey: .watchConfig) ?? WatchRuleConfig()
    }
}

/// 一键场景剧本（例如「写代码套装」「外企评审套装」「盯盘套装」）
public struct ScenePreset: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var name: String
    public var symbolName: String
    public var pins: [ScenePinTemplate]
    public var enableStealth: Bool
    public var autoOpenStandaloneListen: Bool
    public var createdAt: Date
    public var lastUsedAt: Date?

    public var canonicalBundleKey: String? {
        SceneCoOccurrenceTracker.canonicalKey(for: pins.map(\.source.bundleID))
    }

    public init(
        id: UUID = UUID(),
        name: String,
        symbolName: String = "rectangle.3.group",
        pins: [ScenePinTemplate],
        enableStealth: Bool = false,
        autoOpenStandaloneListen: Bool = false,
        createdAt: Date = Date(),
        lastUsedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.symbolName = symbolName
        self.pins = pins
        self.enableStealth = enableStealth
        self.autoOpenStandaloneListen = autoOpenStandaloneListen
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        symbolName = try c.decodeIfPresent(String.self, forKey: .symbolName) ?? "rectangle.3.group"
        pins = try c.decodeIfPresent([ScenePinTemplate].self, forKey: .pins) ?? []
        enableStealth = try c.decodeIfPresent(Bool.self, forKey: .enableStealth) ?? false
        autoOpenStandaloneListen = try c.decodeIfPresent(Bool.self, forKey: .autoOpenStandaloneListen) ?? false
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        lastUsedAt = try c.decodeIfPresent(Date.self, forKey: .lastUsedAt)
    }
}

public struct SceneCoOccurrenceSuggestion: Sendable, Equatable, Identifiable {
    public let id: String
    public let bundleIDs: [String]
    public let appNames: [String]
    public let seenCount: Int
    public let suggestedName: String

    public init(
        id: String,
        bundleIDs: [String],
        appNames: [String],
        seenCount: Int,
        suggestedName: String
    ) {
        self.id = id
        self.bundleIDs = bundleIDs
        self.appNames = appNames
        self.seenCount = seenCount
        self.suggestedName = suggestedName
    }
}

public struct SceneCoOccurrenceState: Codable, Sendable, Equatable {
    public var pairCounts: [String: Int]
    public var bundleDisplayNames: [String: String]
    public var dismissedKeys: Set<String>

    public init(
        pairCounts: [String: Int] = [:],
        bundleDisplayNames: [String: String] = [:],
        dismissedKeys: Set<String> = []
    ) {
        self.pairCounts = pairCounts
        self.bundleDisplayNames = bundleDisplayNames
        self.dismissedKeys = dismissedKeys
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pairCounts = try c.decodeIfPresent([String: Int].self, forKey: .pairCounts) ?? [:]
        bundleDisplayNames = try c.decodeIfPresent([String: String].self, forKey: .bundleDisplayNames) ?? [:]
        dismissedKeys = try c.decodeIfPresent(Set<String>.self, forKey: .dismissedKeys) ?? []
    }
}

/// 高频共现组合自发现：记录用户同时打开的多窗应用组合，达到阈值时轻提示一键存为剧本
public enum SceneCoOccurrenceTracker {
    private static let ignoredBundleIDs: Set<String> = [
        "",
        "com.apple.windowserver.display",
        "com.apple.spaces.region"
    ]

    public static func canonicalKey(for bundleIDs: [String]) -> String? {
        let filtered = Set(
            bundleIDs
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !ignoredBundleIDs.contains($0) }
        )
        guard (2...5).contains(filtered.count) else { return nil }
        return filtered.sorted().joined(separator: "+")
    }

    @discardableResult
    public static func recordActiveCombo(
        apps: [(bundleID: String, appName: String)],
        state: inout SceneCoOccurrenceState
    ) -> String? {
        for app in apps {
            let cleanID = app.bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanName = app.appName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !ignoredBundleIDs.contains(cleanID) && !cleanName.isEmpty {
                state.bundleDisplayNames[cleanID] = cleanName
            }
        }
        guard let key = canonicalKey(for: apps.map(\.bundleID)) else { return nil }
        state.pairCounts[key, default: 0] += 1
        return key
    }

    public static func nextSuggestion(
        state: SceneCoOccurrenceState,
        existingPresets: [ScenePreset],
        threshold: Int = 3
    ) -> SceneCoOccurrenceSuggestion? {
        let coveredKeys = Set(existingPresets.compactMap(\.canonicalBundleKey))
        let ranked = state.pairCounts.sorted { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value > rhs.value }
            return lhs.key < rhs.key
        }

        for (key, count) in ranked {
            guard count >= threshold else { break }
            guard !state.dismissedKeys.contains(key), !coveredKeys.contains(key) else { continue }
            let bundleIDs = key.components(separatedBy: "+").filter { !$0.isEmpty }
            guard bundleIDs.count >= 2 else { continue }
            let names = bundleIDs.map { state.bundleDisplayNames[$0] ?? $0 }
            let suggestedName = names.prefix(3).joined(separator: " + ")
            return SceneCoOccurrenceSuggestion(
                id: key,
                bundleIDs: bundleIDs,
                appNames: names,
                seenCount: count,
                suggestedName: suggestedName
            )
        }
        return nil
    }
}
