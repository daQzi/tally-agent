import DingPinCore
import Foundation

@MainActor protocol AgentEngine {
    func reply(to prompt: FusedCopilotPrompt, image: Data?, model: String) async throws -> String
}

struct PiBotEngine: AgentEngine {
    let router: ReasoningRouter
    let config: ListenSettingsConfig
    let key: String
    func reply(to prompt: FusedCopilotPrompt, image: Data?, model: String) async throws -> String {
        var cfg = config
        // No shell, MCP tools, cross-provider fallback, or inherited fast-model override.
        guard cfg.preferredProvider != .localCLIAgent else { throw CocoaError(.featureUnsupported) }
        cfg.fallbackProviderEnabled = false
        cfg.fastModelName = ""
        if !model.isEmpty { cfg.openAIModel = model; cfg.ollamaModel = model }
        var output = ""
        for try await part in router.streamFastAgentTurn(prompt: prompt, config: cfg, apiKey: key, attachedImageJPEG: image) {
            try Task.checkCancellation()
            output += part
        }
        guard !output.isEmpty else { throw CocoaError(.fileReadUnknown) }
        return output
    }
}
