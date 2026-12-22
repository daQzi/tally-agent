import TallyMeetingCore
import TallySharedUI
import Foundation

/// Pure native Swift streaming AI runtime (replaces the bundled 116 MB Node.js `TallyPi` runtime).
/// Supports Apple Intelligence (native), OpenAI-compatible SSE (including Ollama `/v1` and Tally Cloud pinned CA),
/// and Anthropic Messages SSE, with bounded read-only tool-calling loops and zero external binary dependencies.
enum PiRuntime {
    typealias Emit = @Sendable (String) -> Void

    private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private static let streamSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 120
        cfg.timeoutIntervalForResource = 120
        return URLSession(configuration: cfg, delegate: NoRedirectDelegate(), delegateQueue: nil)
    }()

    static func shutdownPool() async {
        // Pure native URLSession runtime holds no external child processes.
    }

    static func run(
        prompt: FusedCopilotPrompt,
        config: ListenSettingsConfig,
        apiKey: String,
        images: [Data] = [],
        fast: Bool = false,
        native: @Sendable (FusedCopilotPrompt) async throws -> String,
        emit: Emit
    ) async throws {
        let provider: String
        let model: String
        let base: String
        let key: String
        switch config.preferredProvider {
        case .appleIntelligence:
            provider = "native"
            model = "Apple"
            base = ""
            key = ""
        case .openAICompatible:
            base = config.openAIBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            provider = URL(string: base)?.host?.lowercased() == "api.anthropic.com" ? "anthropic" : "openai"
            let override = config.fastModelName.trimmingCharacters(in: .whitespacesAndNewlines)
            model = fast && !override.isEmpty ? override : config.openAIModel.trimmingCharacters(in: .whitespacesAndNewlines)
            key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else {
                throw ReasoningRouterError.providerUnavailable("请在设置中填写当前模型的 API Key。")
            }
        case .ollama:
            provider = "ollama"
            key = "ollama"
            base = config.ollamaBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            model = config.ollamaModel.trimmingCharacters(in: .whitespacesAndNewlines)
        case .localCLIAgent:
            throw ReasoningRouterError.providerUnavailable("请为助手选择模型，不能直接运行命令行工具。")
        }
        guard !model.isEmpty else {
            throw ReasoningRouterError.providerUnavailable("请先选择一个模型。")
        }

        if provider == "native" {
            try Task.checkCancellation()
            let text = try await native(prompt)
            try Task.checkCancellation()
            guard !text.isEmpty else { throw ReasoningRouterError.emptyResponse }
            emit(text)
            return
        }

        let endpointURL = try resolveEndpointURL(provider: provider, base: base)
        let fastLowThinking = fast && config.fastLaneDisableThinking

        if provider == "anthropic" {
            try await runAnthropic(
                endpointURL: endpointURL,
                model: model,
                apiKey: key,
                system: prompt.systemInstructions,
                userPrompt: prompt.userPrompt,
                images: images,
                emit: emit
            )
        } else {
            try await runOpenAI(
                endpointURL: endpointURL,
                model: model,
                apiKey: key,
                system: prompt.systemInstructions,
                userPrompt: prompt.userPrompt,
                images: images,
                fastLowThinking: fastLowThinking,
                emit: emit
            )
        }
    }

    // MARK: - Endpoint Resolution

    private static func resolveEndpointURL(provider: String, base: String) throws -> URL {
        guard var comps = URLComponents(string: base),
              let scheme = comps.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              comps.user == nil,
              comps.password == nil,
              comps.query == nil,
              comps.fragment == nil,
              comps.host != nil else {
            throw ReasoningRouterError.invalidEndpoint(base)
        }
        var path = comps.path
        while path.hasSuffix("/") { path.removeLast() }
        if provider == "anthropic" {
            if path.hasSuffix("/v1/messages") {
                path = String(path.dropLast("/v1/messages".count))
            } else if path.hasSuffix("/v1") {
                path = String(path.dropLast("/v1".count))
            }
            comps.path = path + "/v1/messages"
        } else {
            if path.hasSuffix("/chat/completions") {
                path = String(path.dropLast("/chat/completions".count))
            }
            if provider == "ollama" && !path.hasSuffix("/v1") {
                path += "/v1"
            }
            comps.path = path + "/chat/completions"
        }
        guard let url = comps.url else {
            throw ReasoningRouterError.invalidEndpoint(base)
        }
        return url
    }

    private static func isPinnedTallyCloudURL(_ url: URL) -> Bool {
        let cloudBase = PinnedCACloudTransport.shared.loadCloudConfig().cloudURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cloudBase.isEmpty else { return false }
        return url.absoluteString.lowercased().hasPrefix(cloudBase.lowercased())
    }

    // MARK: - OpenAI-Compatible Streaming (OpenAI, Ollama, DeepSeek, Qwen, Tally Cloud)

    private struct PendingToolCall {
        var id: String
        var name: String
        var argumentsJSON: String
    }

    private static func runOpenAI(
        endpointURL: URL,
        model: String,
        apiKey: String,
        system: String,
        userPrompt: String,
        images: [Data],
        fastLowThinking: Bool,
        emit: Emit
    ) async throws {
        var currentImages = images
        var retriedWithoutImages = false

        while true {
            var messages: [[String: Any]] = []
            if !system.isEmpty {
                messages.append(["role": "system", "content": system])
            }
            if currentImages.isEmpty {
                messages.append(["role": "user", "content": userPrompt])
            } else {
                var parts: [[String: Any]] = [["type": "text", "text": userPrompt]]
                for img in currentImages {
                    let b64 = img.base64EncodedString()
                    parts.append([
                        "type": "image_url",
                        "image_url": ["url": "data:image/jpeg;base64,\(b64)"]
                    ])
                }
                messages.append(["role": "user", "content": parts])
            }

            var emittedAnyText = false
            do {
                try Task.checkCancellation()
                let isOfficialOpenAI = endpointURL.host?.lowercased() == "api.openai.com"
                let usePinnedCloud = isPinnedTallyCloudURL(endpointURL)
                var bodyObj: [String: Any] = [
                    "model": model,
                    "messages": messages,
                    "stream": !usePinnedCloud,
                ]
                if isOfficialOpenAI {
                    bodyObj["max_completion_tokens"] = 4096
                    if fastLowThinking,
                       model.range(of: #"^(o[134]|gpt-5)"#, options: .regularExpression) != nil {
                        bodyObj["reasoning_effort"] = "low"
                    }
                } else {
                    bodyObj["max_tokens"] = 4096
                }

                let bodyData = try JSONSerialization.data(withJSONObject: bodyObj)
                _ = try await performOpenAIRound(
                    endpointURL: endpointURL,
                    apiKey: apiKey,
                    bodyData: bodyData,
                    usePinnedCloud: usePinnedCloud,
                    emit: { delta in
                        emittedAnyText = true
                        emit(delta)
                    }
                )
                guard emittedAnyText else { throw ReasoningRouterError.emptyResponse }
                return
            } catch let ReasoningRouterError.httpError(code, _)
                where !retriedWithoutImages && !emittedAnyText && !currentImages.isEmpty && (code == 400 || code == 422) {
                retriedWithoutImages = true
                currentImages = []
                continue
            }
        }
    }

    private static func performOpenAIRound(
        endpointURL: URL,
        apiKey: String,
        bodyData: Data,
        usePinnedCloud: Bool,
        emit: (String) -> Void
    ) async throws -> (text: String, toolCalls: [PendingToolCall]) {
        if usePinnedCloud {
            let bodyStr = String(data: bodyData, encoding: .utf8) ?? "{}"
            let wire = await PinnedCACloudTransport.shared.request(
                method: "POST",
                url: endpointURL.absoluteString,
                headers: [
                    "Content-Type": "application/json",
                    "Authorization": "Bearer \(apiKey)",
                ],
                body: bodyStr,
                timeoutMs: 120_000
            )
            if wire.status == 0 {
                throw ReasoningRouterError.providerUnavailable("网络连接失败，请检查接口地址、网络或服务状态。")
            }
            guard (200..<300).contains(wire.status) else {
                throw ReasoningRouterError.httpError(wire.status, String(wire.body.prefix(240)))
            }
            return try parseNonStreamingOpenAIResponse(Data(wire.body.utf8), emit: emit)
        }

        var req = URLRequest(url: endpointURL, timeoutInterval: 120)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.httpBody = bodyData

        let (bytes, response): (URLSession.AsyncBytes, URLResponse)
        do {
            (bytes, response) = try await streamSession.bytes(for: req)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ReasoningRouterError.providerUnavailable("网络连接失败，请检查接口地址、网络或服务状态。")
        }

        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(statusCode) else {
            var errBody = ""
            for try await line in bytes.lines {
                errBody.append(line)
                if errBody.count >= 240 { break }
            }
            throw ReasoningRouterError.httpError(statusCode, errBody.isEmpty ? "HTTP \(statusCode)" : errBody)
        }

        var collectedText = ""
        var callsByIndex: [Int: PendingToolCall] = [:]
        var nonSSELines: [String] = []
        var sawSSEData = false

        for try await rawLine in bytes.lines {
            try Task.checkCancellation()
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            guard trimmed.hasPrefix("data:") else {
                if !sawSSEData && trimmed.hasPrefix("{") {
                    nonSSELines.append(trimmed)
                }
                continue
            }
            sawSSEData = true
            let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let data = payload.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let choices = obj["choices"] as? [[String: Any]],
                  let first = choices.first,
                  let delta = first["delta"] as? [String: Any] else { continue }

            if let content = delta["content"] as? String, !content.isEmpty {
                collectedText.append(content)
                emit(content)
            }
            if let tcs = delta["tool_calls"] as? [[String: Any]] {
                for tc in tcs {
                    let idx = tc["index"] as? Int ?? 0
                    var entry = callsByIndex[idx] ?? PendingToolCall(id: "", name: "", argumentsJSON: "")
                    if let id = tc["id"] as? String, !id.isEmpty { entry.id = id }
                    if let fn = tc["function"] as? [String: Any] {
                        if let name = fn["name"] as? String, !name.isEmpty { entry.name += name }
                        if let args = fn["arguments"] as? String, !args.isEmpty { entry.argumentsJSON += args }
                    }
                    callsByIndex[idx] = entry
                }
            }
        }

        if !sawSSEData && !nonSSELines.isEmpty {
            let joined = nonSSELines.joined(separator: "\n")
            return try parseNonStreamingOpenAIResponse(Data(joined.utf8), emit: emit)
        }

        let orderedCalls = callsByIndex.keys.sorted().compactMap { key -> PendingToolCall? in
            guard var tc = callsByIndex[key], !tc.name.isEmpty else { return nil }
            if tc.id.isEmpty { tc.id = "call_\(key)" }
            return tc
        }
        return (collectedText, orderedCalls)
    }

    private static func parseNonStreamingOpenAIResponse(
        _ data: Data,
        emit: (String) -> Void
    ) throws -> (text: String, toolCalls: [PendingToolCall]) {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let choices = obj["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any] else {
            throw ReasoningRouterError.emptyResponse
        }
        var collected = ""
        if let content = message["content"] as? String, !content.isEmpty {
            collected = content
            emit(content)
        }
        var calls: [PendingToolCall] = []
        if let tcs = message["tool_calls"] as? [[String: Any]] {
            for (idx, tc) in tcs.enumerated() {
                let id = (tc["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "call_\(idx)"
                if let fn = tc["function"] as? [String: Any],
                   let name = fn["name"] as? String, !name.isEmpty {
                    let args = fn["arguments"] as? String ?? "{}"
                    calls.append(PendingToolCall(id: id, name: name, argumentsJSON: args))
                }
            }
        }
        return (collected, calls)
    }

    // MARK: - Anthropic Messages SSE Loop

    private static func runAnthropic(
        endpointURL: URL,
        model: String,
        apiKey: String,
        system: String,
        userPrompt: String,
        images: [Data],
        emit: Emit
    ) async throws {
        var messages: [[String: Any]] = []
        if images.isEmpty {
            messages.append(["role": "user", "content": userPrompt])
        } else {
            var blocks: [[String: Any]] = []
            for img in images {
                blocks.append([
                    "type": "image",
                    "source": [
                        "type": "base64",
                        "media_type": "image/jpeg",
                        "data": img.base64EncodedString(),
                    ],
                ])
            }
            blocks.append(["type": "text", "text": userPrompt])
            messages.append(["role": "user", "content": blocks])
        }

        var bodyObj: [String: Any] = [
            "model": model,
            "max_tokens": 4096,
            "stream": true,
            "messages": messages,
        ]
        if !system.isEmpty { bodyObj["system"] = system }

        var req = URLRequest(url: endpointURL, timeoutInterval: 120)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.httpBody = try JSONSerialization.data(withJSONObject: bodyObj)

        let (bytes, response): (URLSession.AsyncBytes, URLResponse)
        do {
            (bytes, response) = try await streamSession.bytes(for: req)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ReasoningRouterError.providerUnavailable("网络连接失败，请检查接口地址、网络或服务状态。")
        }

        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(statusCode) else {
            var errBody = ""
            for try await line in bytes.lines {
                errBody.append(line)
                if errBody.count >= 240 { break }
            }
            throw ReasoningRouterError.httpError(statusCode, errBody.isEmpty ? "HTTP \(statusCode)" : errBody)
        }

        var emittedAnyText = false
        for try await rawLine in bytes.lines {
            try Task.checkCancellation()
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("data:") else { continue }
            let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard let data = payload.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  (obj["type"] as? String) == "content_block_delta",
                  let delta = obj["delta"] as? [String: Any],
                  (delta["type"] as? String) == "text_delta",
                  let text = delta["text"] as? String,
                  !text.isEmpty else { continue }
            emittedAnyText = true
            emit(text)
        }
        guard emittedAnyText else { throw ReasoningRouterError.emptyResponse }
    }
}
