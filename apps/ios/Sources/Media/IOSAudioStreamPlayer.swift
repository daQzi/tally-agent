import AVFoundation
import Foundation

/// Low-latency PCM S16LE audio player powered by `AVAudioEngine` + `AVAudioPlayerNode`.
public final class IOSAudioStreamPlayer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.tally.ios.audio", qos: .userInteractive)
    private var engine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var currentSampleRate: Double = 0
    private var currentChannels: UInt32 = 0
    private var audioFormat: AVAudioFormat?
    private var pendingBuffers: Int = 0
    private let maxPendingBuffers = 12
    public private(set) var isMuted: Bool = false

    public init() {}

    public func setMuted(_ muted: Bool) {
        queue.async { [weak self] in
            self?.isMuted = muted
            if muted {
                self?.playerNode?.stop()
                self?.playerNode?.play()
                self?.pendingBuffers = 0
            }
        }
    }

    public func stop() {
        queue.async { [weak self] in
            self?.playerNode?.stop()
            self?.engine?.stop()
            self?.engine = nil
            self?.playerNode = nil
            self?.audioFormat = nil
            self?.currentSampleRate = 0
            self?.currentChannels = 0
            self?.pendingBuffers = 0
        }
    }

    public func consumeFrame(_ packet: EncodedAudioPacket) {
        // Codec 1 = interleaved 16-bit signed PCM (host capture stream)
        guard packet.codec == 1, !packet.data.isEmpty else { return }
        queue.async { [weak self] in
            guard let self, !self.isMuted else { return }
            let sr = Double(max(8000, packet.sampleRate))
            let ch = UInt32(max(1, min(2, Int(packet.channels))))
            if self.engine == nil || self.currentSampleRate != sr || self.currentChannels != ch {
                self.setupEngine(sampleRate: sr, channels: ch)
            }
            guard let player = self.playerNode,
                  let fmt = self.audioFormat,
                  self.pendingBuffers < self.maxPendingBuffers
            else {
                return
            }

            let bytesPerFrame = Int(ch) * MemoryLayout<Int16>.size
            let frameCount = packet.data.count / bytesPerFrame
            guard frameCount > 0,
                  let pcm = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frameCount))
            else { return }
            pcm.frameLength = AVAudioFrameCount(frameCount)

            guard let channelData = pcm.floatChannelData else { return }
            packet.data.withUnsafeBytes { rawBuf in
                guard let samples = rawBuf.bindMemory(to: Int16.self).baseAddress else { return }
                let scale: Float = 1.0 / 32768.0
                if ch == 1 {
                    let dst = channelData[0]
                    for i in 0..<frameCount {
                        dst[i] = Float(samples[i]) * scale
                    }
                } else {
                    let left = channelData[0]
                    let right = channelData[1]
                    for i in 0..<frameCount {
                        left[i] = Float(samples[i * 2]) * scale
                        right[i] = Float(samples[i * 2 + 1]) * scale
                    }
                }
            }

            self.pendingBuffers += 1
            player.scheduleBuffer(pcm) { [weak self] in
                self?.queue.async {
                    guard let self else { return }
                    self.pendingBuffers = max(0, self.pendingBuffers - 1)
                }
            }
        }
    }

    private func setupEngine(sampleRate: Double, channels: UInt32) {
        playerNode?.stop()
        engine?.stop()

        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)

        guard let fmt = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: AVAudioChannelCount(channels),
            interleaved: false
        ) else { return }

        let eng = AVAudioEngine()
        let node = AVAudioPlayerNode()
        eng.attach(node)
        eng.connect(node, to: eng.mainMixerNode, format: fmt)

        do {
            try eng.start()
            node.play()
            self.engine = eng
            self.playerNode = node
            self.audioFormat = fmt
            self.currentSampleRate = sampleRate
            self.currentChannels = channels
            self.pendingBuffers = 0
        } catch {
            self.engine = nil
            self.playerNode = nil
        }
    }
}
