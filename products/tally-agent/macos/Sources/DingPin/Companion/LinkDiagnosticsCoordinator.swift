import AppKit
import DingPinCore
import Foundation
import Observation

@MainActor
@Observable
public final class LinkDiagnosticsCoordinator {
    public var isRunning: Bool = false
    public var isCanceling: Bool = false
    public var progressMessage: String = ""
    public var activeTargetKey: String = ""
    public var latestReport: LinkDiagReportModel?
    public var latestEvaluation: EvaluatedLinkDiagnosis?
    public var lastCheckedAt: Date?
    public var errorMessage: String?
    public var copiedBadgeText: String?

    private var cachedReports: [String: (report: LinkDiagReportModel, checkedAt: Date)] = [:]
    private var copiedResetTask: Task<Void, Never>?

    public init() {}

    func selectTargetKey(_ key: String) {
        activeTargetKey = key
        if let cached = cachedReports[key] {
            latestReport = cached.report
            latestEvaluation = LinkDiagnosisEvaluator.evaluate(report: cached.report)
            lastCheckedAt = cached.checkedAt
            errorMessage = cached.report.ok ? nil : cached.report.error
        } else {
            latestReport = nil
            latestEvaluation = nil
            lastCheckedAt = nil
            errorMessage = nil
        }
    }

    func runActiveSessionDiagnosis(bridge: OpenUUBridge?) {
        guard let bridge else { return }
        beginRun(targetKey: "__live_session__")
        let ok = bridge.diagnoseActiveSession(
            onProgress: { [weak self] step in
                Task { @MainActor [weak self] in
                    self?.handleProgress(step)
                }
            },
            onResult: { [weak self] json in
                Task { @MainActor [weak self] in
                    self?.handleResultJSON(json, cacheKey: "__live_session__")
                }
            }
        )
        if !ok {
            finishWithError(L10n.tr("diag.fail_hero_title", default: "Unable to start live link diagnosis"))
        }
    }

    func runTargetDiagnosis(bridge: OpenUUBridge?, target: String, defaultPort: UInt16 = 39481, pin: String) {
        guard let bridge else { return }
        let trimmedTarget = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTarget.isEmpty else {
            errorMessage = L10n.tr("diag.pw_required_desc", default: "Target code or address is empty")
            return
        }
        beginRun(targetKey: trimmedTarget)
        let ok = bridge.diagnoseTarget(
            target: trimmedTarget,
            defaultPort: defaultPort,
            pin: pin.trimmingCharacters(in: .whitespacesAndNewlines),
            onProgress: { [weak self] step in
                Task { @MainActor [weak self] in
                    self?.handleProgress(step)
                }
            },
            onResult: { [weak self] json in
                Task { @MainActor [weak self] in
                    self?.handleResultJSON(json, cacheKey: trimmedTarget)
                }
            }
        )
        if !ok {
            finishWithError(L10n.tr("diag.fail_hero_title", default: "Unable to start link diagnosis"))
        }
    }

    func cancel(bridge: OpenUUBridge?) {
        guard isRunning else { return }
        isCanceling = true
        bridge?.cancelDiagnosis()
    }

    func copyDirectRules(coordURL: String, relayURL: String, enablePublicFallback: Bool) {
        let managed = ManagedNetworkEndpoints.current
        let text = LinkDiagnosisEvaluator.buildProxyDirectRulesSnippet(
            coordURL: coordURL,
            relayURL: relayURL,
            enablePublicFallback: enablePublicFallback,
            directDomains: managed.direct_domains,
            stunHosts: managed.stun_hosts
        )
        copyToPasteboard(text, badge: L10n.tr("diag.copied_btn", default: "Copied"))
    }

    func copyRouterAIPrompt() {
        guard let report = latestReport, let evaluated = latestEvaluation else { return }
        let text = LinkDiagnosisEvaluator.buildRouterAIPrompt(report: report, evaluated: evaluated)
        copyToPasteboard(text, badge: L10n.tr("diag.copied_btn", default: "Copied"))
    }

    func copyProxyAIPrompt(coordURL: String, relayURL: String, enablePublicFallback: Bool) {
        guard let report = latestReport, let evaluated = latestEvaluation else { return }
        let managed = ManagedNetworkEndpoints.current
        let text = LinkDiagnosisEvaluator.buildProxyAIPrompt(
            report: report,
            evaluated: evaluated,
            coordURL: coordURL,
            relayURL: relayURL,
            enablePublicFallback: enablePublicFallback,
            directDomains: managed.direct_domains,
            stunHosts: managed.stun_hosts
        )
        copyToPasteboard(text, badge: L10n.tr("diag.copied_btn", default: "Copied"))
    }

    func copyFullReport(targetLabel: String) {
        guard let report = latestReport, let evaluated = latestEvaluation else { return }
        let text = LinkDiagnosisEvaluator.buildCopyableReport(
            targetLabel: targetLabel,
            report: report,
            evaluated: evaluated
        )
        copyToPasteboard(text, badge: L10n.tr("diag.copied_btn", default: "Copied"))
    }

    private func beginRun(targetKey: String) {
        isRunning = true
        isCanceling = false
        activeTargetKey = targetKey
        errorMessage = nil
        progressMessage = L10n.tr("diag.stage_handshake", default: "Authenticating and opening encrypted diagnostic channel…")
    }

    private func handleProgress(_ rawStep: String) {
        progressMessage = Self.localizedStageText(rawStep)
    }

    private func handleResultJSON(_ json: String, cacheKey: String) {
        isRunning = false
        isCanceling = false
        progressMessage = ""
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(LinkDiagReportModel.self, from: data) else {
            errorMessage = "Invalid diagnostics report JSON"
            return
        }
        let evaluated = LinkDiagnosisEvaluator.evaluate(report: decoded)
        let now = Date()
        cachedReports[cacheKey] = (decoded, now)
        latestReport = decoded
        latestEvaluation = evaluated
        lastCheckedAt = now
        errorMessage = decoded.ok ? nil : (decoded.error.isEmpty ? evaluated.heroSummary : decoded.error)
    }

    private func finishWithError(_ message: String) {
        isRunning = false
        isCanceling = false
        progressMessage = ""
        errorMessage = message
    }

    private func copyToPasteboard(_ text: String, badge: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedBadgeText = badge
        copiedResetTask?.cancel()
        copiedResetTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            self?.copiedBadgeText = nil
        }
    }

    static func localizedStageText(_ raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch lower {
        case "handshake", "stage_handshake":
            return L10n.tr("diag.stage_handshake", default: "Authenticating and opening encrypted diagnostic channel…")
        case "path", "stage_path":
            return L10n.tr("diag.stage_path", default: "Checking P2P direct path upgrade & local proxy environment…")
        case "latency", "stage_latency":
            return L10n.tr("diag.stage_latency", default: "Sampling round-trip latency and jitter spikes…")
        case "bandwidth", "stage_bandwidth":
            return L10n.tr("diag.stage_bandwidth", default: "Measuring host-to-client video bandwidth and packet loss…")
        case "summary", "stage_summary":
            return L10n.tr("diag.stage_summary", default: "Summarizing dual-end codec and system health…")
        default:
            return raw.isEmpty
                ? L10n.tr("diag.running_hint", default: "Exchanging encrypted probe packets with the remote device…")
                : raw
        }
    }
}
