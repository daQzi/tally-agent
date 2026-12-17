import Foundation

/// One new matching alert arms exactly one short-lived approval. Window bindings
/// include the task generation; invalidation never silently re-targets a plan.
public struct StudioWorkflow: Identifiable {
    public var id: String { plan.id }
    public private(set) var plan: StudioPlan
    public let sourceKey, targetKey: String
    private let started: Date
    private var deadline: Date?
    public init?(source: String, target: String, text: String, action: String, sourceKey: String, targetKey: String, now: Date) {
        guard !sourceKey.isEmpty, !targetKey.isEmpty, source != target, !text.isEmpty, text.count <= 80,
              ["raise", "refresh"].contains(action) else { return nil }
        self.sourceKey = sourceKey; self.targetKey = targetKey; started = now
        plan = StudioPlan(id: UUID().uuidString, source: source, target: target, text: text, action: action)
    }
    public mutating func observe(_ event: ObservationEvent, now: Date) {
        guard deadline == nil, event.at > started, event.handled == false,
              event.text.localizedCaseInsensitiveContains(plan.text) else { return }
        plan.evidence = String(event.text.prefix(360))
        plan.approval = UUID().uuidString; deadline = now.addingTimeInterval(90)
    }
    public func valid(source: String?, target: String?, now: Date) -> Bool {
        source == sourceKey && target == targetKey && (deadline.map { now < $0 } ?? true)
    }
    public mutating func consume(_ approval: String, source: String?, target: String?, now: Date) -> Bool {
        guard !approval.isEmpty, plan.approval == approval, valid(source: source, target: target, now: now) else { return false }
        deadline = .distantPast; plan.approval = ""
        return true
    }
}
