import AVFoundation
import Foundation

/// Soft, rate-limited native TTS alert announcer (`AVSpeechSynthesizer`) requiring zero network calls.
@MainActor
public final class SpeechNotifier {
    private let synthesizer = AVSpeechSynthesizer()
    private var lastSpokenAt: Date = .distantPast
    private let minInterval: TimeInterval = 4.0

    public init() {}

    public func speak(_ text: String, volume: Float, force: Bool = false) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let now = Date()
        if !force && now.timeIntervalSince(lastSpokenAt) < minInterval {
            return
        }
        lastSpokenAt = now

        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }

        let utterance = AVSpeechUtterance(string: clean)
        utterance.volume = min(max(volume, 0.1), 1.0)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.04
        let lang = containsCJK(clean) ? "zh-CN" : "en-US"
        utterance.voice = AVSpeechSynthesisVoice(language: lang)
        synthesizer.speak(utterance)
    }

    public func stop() {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }

    private func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)
        }
    }
}
