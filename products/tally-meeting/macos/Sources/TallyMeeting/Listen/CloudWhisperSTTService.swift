import TallyMeetingCore
import TallySharedUI
import Foundation

/// BYO OpenAI 兼容 `/audio/transcriptions` 云端高精度转写客户端（支持 OpenAI Whisper、Groq Whisper v3 Turbo、硅基流动 SenseVoice 等）
public final class CloudWhisperSTTService: @unchecked Sendable {
    private struct PendingUpload {
        let samples: [Float]
        let elapsed: TimeInterval
        let isForcedContinuation: Bool
    }

    private final class ChannelPipeline {
        let segmenter = AdaptiveSpeechSegmenter(
            sampleRate: 16_000,
            silenceCommitDuration: 1.15,
            softMaxDuration: 15.0,
            hardMaxDuration: 20.0,
            shortPauseDuration: 0.22,
            minSegmentDuration: 0.50,
            preRollDuration: 0.35,
            overlapDuration: 0.35
        )
        var queue: [PendingUpload] = []
        var workerRunning = false
        var lastTailText = ""
    }

    private let lock = NSLock()
    private var channels: [TranscriptSpeaker: ChannelPipeline] = [
        .window: ChannelPipeline(),
        .mic: ChannelPipeline()
    ]
    private var sessionStartedAt = Date()
    private var baseURLString = ""
    private var modelName = "whisper-1"
    private var apiKey = ""
    private var languageCode = "zh"
    private var promptHint = ""
    private var isActive = false
    private var flushTimer: DispatchSourceTimer?

    public var onFinalSegment: (@Sendable (TranscriptSpeaker, String, TimeInterval) -> Void)?
    public var onErrorMessage: (@Sendable (String) -> Void)?

    public init() {}

    public func start(
        baseURL: String,
        model: String,
        apiKey: String,
        localeIdentifier: String,
        dictionaryTerms: [String]
    ) {
        stop()
        let shortLang = LocalONNXModelCatalog.normalizedShortLanguageCode(forLocale: localeIdentifier) ?? ""
        let hint = dictionaryTerms.prefix(40).joined(separator: "，")
        lock.withLock {
            self.baseURLString = baseURL
            self.modelName = model.isEmpty ? "whisper-1" : model
            self.apiKey = apiKey
            self.languageCode = shortLang
            self.promptHint = hint
            self.sessionStartedAt = Date()
            self.channels[.window] = ChannelPipeline()
            self.channels[.mic] = ChannelPipeline()
            self.isActive = true
        }

        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + .milliseconds(400), repeating: .milliseconds(400))
        timer.setEventHandler { [weak self] in
            self?.checkSegmentsDue()
        }
        lock.withLock { flushTimer = timer }
        timer.resume()
    }

    public func updateDictionaryTerms(_ terms: [String]) {
        lock.withLock {
            promptHint = terms.prefix(40).joined(separator: "，")
        }
    }

    public func appendSamples(_ chunk: SendablePCMChunk, speaker: TranscriptSpeaker) {
        let elapsed = max(0, Date().timeIntervalSince(lock.withLock { sessionStartedAt }))
        let ready: AdaptiveSpeechSegmenter.SegmentOutput? = lock.withLock {
            guard isActive, let pipe = channels[speaker] else { return nil }
            return pipe.segmenter.appendChunk(samples: chunk.monoSamples, rms: chunk.rms, atElapsed: elapsed)
        }
        if let ready {
            enqueueSegment(ready, speaker: speaker)
        }
    }

    public func stop() {
        let timer = lock.withLock { () -> DispatchSourceTimer? in
            isActive = false
            channels[.window] = ChannelPipeline()
            channels[.mic] = ChannelPipeline()
            let t = flushTimer
            flushTimer = nil
            return t
        }
        timer?.cancel()
    }

    private func checkSegmentsDue() {
        let elapsed = max(0, Date().timeIntervalSince(lock.withLock { sessionStartedAt }))
        var pending: [(TranscriptSpeaker, AdaptiveSpeechSegmenter.SegmentOutput)] = []

        lock.withLock {
            guard isActive else { return }
            for speaker in [TranscriptSpeaker.window, TranscriptSpeaker.mic] {
                guard let pipe = channels[speaker],
                      let seg = pipe.segmenter.flushIfIdle(atElapsed: elapsed) else { continue }
                pending.append((speaker, seg))
            }
        }

        for (speaker, seg) in pending {
            enqueueSegment(seg, speaker: speaker)
        }
    }

    private func enqueueSegment(_ segment: AdaptiveSpeechSegmenter.SegmentOutput, speaker: TranscriptSpeaker) {
        let shouldLaunchWorker: Bool = lock.withLock {
            guard isActive, let pipe = channels[speaker] else { return false }
            if pipe.queue.count >= 6 {
                pipe.queue.removeFirst(pipe.queue.count - 5)
            }
            pipe.queue.append(PendingUpload(
                samples: segment.samples,
                elapsed: segment.startElapsed,
                isForcedContinuation: segment.isForcedContinuation
            ))
            guard !pipe.workerRunning else { return false }
            pipe.workerRunning = true
            return true
        }
        if shouldLaunchWorker {
            runSerialWorker(speaker: speaker)
        }
    }

    private func runSerialWorker(speaker: TranscriptSpeaker) {
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            while true {
                let jobState: (PendingUpload, URL, String, String, String, String)? = self.lock.withLock {
                    guard self.isActive,
                          let pipe = self.channels[speaker],
                          !pipe.queue.isEmpty,
                          let url = self.normalizedAudioURL(base: self.baseURLString),
                          !self.apiKey.isEmpty else {
                        self.channels[speaker]?.workerRunning = false
                        return nil
                    }
                    let job = pipe.queue.removeFirst()
                    let fullPrompt = AdaptiveSpeechSegmenter.buildContextualPrompt(
                        dictionaryHint: self.promptHint,
                        previousTail: pipe.lastTailText,
                        maxTailChars: 30
                    )
                    return (job, url, self.apiKey, self.modelName, self.languageCode, fullPrompt)
                }
                guard let (job, url, key, model, lang, fullPrompt) = jobState else { break }

                let wavData = PCM16WAVEncoder.encodeMono16BitWAV(samples: job.samples, sampleRate: 16_000)
                do {
                    let rawText = try await Self.uploadMultipart(
                        url: url,
                        apiKey: key,
                        model: model,
                        language: lang,
                        prompt: fullPrompt,
                        wavData: wavData
                    )
                    let clean = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !clean.isEmpty && !Self.isCommonWhisperHallucination(clean) else { continue }

                    let emittedText: String = self.lock.withLock {
                        guard let pipe = self.channels[speaker] else { return clean }
                        let previous = pipe.lastTailText
                        pipe.lastTailText = clean
                        if job.isForcedContinuation && !previous.isEmpty {
                            return AdaptiveSpeechSegmenter.mergeTranscriptOverlap(
                                previous: previous,
                                incoming: clean
                            ).appendedSuffix
                        }
                        return clean
                    }
                    guard !emittedText.isEmpty else { continue }
                    let cb = self.lock.withLock { self.onFinalSegment }
                    cb?(speaker, emittedText, job.elapsed)
                } catch {
                    let stillActive = self.lock.withLock { self.isActive }
                    if stillActive {
                        let errCb = self.lock.withLock { self.onErrorMessage }
                        errCb?("云端转写失败：\(error.localizedDescription)")
                    }
                }
            }
        }
    }

    private func normalizedAudioURL(base: String) -> URL? {
        var trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if trimmed.isEmpty { return nil }
        if !trimmed.hasSuffix("/audio/transcriptions") {
            trimmed += "/audio/transcriptions"
        }
        return URL(string: trimmed)
    }

    private static func uploadMultipart(
        url: URL,
        apiKey: String,
        model: String,
        language: String,
        prompt: String,
        wavData: Data
    ) async throws -> String {
        let boundary = "DingPinBoundary-\(UUID().uuidString)"
        var body = Data()

        func appendField(name: String, value: String) {
            body.append(contentsOf: "--\(boundary)\r\n".utf8)
            body.append(contentsOf: "Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8)
            body.append(contentsOf: "\(value)\r\n".utf8)
        }

        appendField(name: "model", value: model)
        if !language.isEmpty {
            appendField(name: "language", value: language)
        }
        if !prompt.isEmpty {
            appendField(name: "prompt", value: prompt)
        }

        body.append(contentsOf: "--\(boundary)\r\n".utf8)
        body.append(contentsOf: "Content-Disposition: form-data; name=\"file\"; filename=\"segment.wav\"\r\n".utf8)
        body.append(contentsOf: "Content-Type: audio/wav\r\n\r\n".utf8)
        body.append(wavData)
        body.append(contentsOf: "\r\n--\(boundary)--\r\n".utf8)

        var req = URLRequest(url: url, timeoutInterval: 25)
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.httpBody = body

        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let msg = String(data: data, encoding: .utf8) ?? "HTTP \(code)"
            throw NSError(domain: "app.tally.stt", code: code, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let text = json["text"] as? String {
            return text
        }
        return ""
    }

    private static func isCommonWhisperHallucination(_ text: String) -> Bool {
        let lower = text.lowercased()
        let blacklist = ["thanks for watching", "subtitle by", "请不吝点赞", "欢迎订阅", "字幕提供"]
        return blacklist.contains { lower.contains($0) }
    }
}
