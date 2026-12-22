import Foundation

/// 纯原生 16-bit Mono WAV 编码器，用于云端 Whisper / SenseVoice 音频分段上传（零第三方依赖）
public enum PCM16WAVEncoder {
    public static func encodeMono16BitWAV(samples: [Float], sampleRate: Int = 16_000) -> Data {
        let clampedRate = UInt32(max(8_000, sampleRate))
        let dataByteCount = UInt32(samples.count * 2)
        let riffChunkSize = UInt32(36) + dataByteCount
        let byteRate = clampedRate * 2
        let blockAlign: UInt16 = 2
        let bitsPerSample: UInt16 = 16
        let audioFormatPCM: UInt16 = 1
        let numChannels: UInt16 = 1

        var data = Data(capacity: 44 + Int(dataByteCount))
        data.append(contentsOf: "RIFF".utf8)
        appendLittleEndian(&data, riffChunkSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendLittleEndian(&data, UInt32(16))
        appendLittleEndian(&data, audioFormatPCM)
        appendLittleEndian(&data, numChannels)
        appendLittleEndian(&data, clampedRate)
        appendLittleEndian(&data, byteRate)
        appendLittleEndian(&data, blockAlign)
        appendLittleEndian(&data, bitsPerSample)
        data.append(contentsOf: "data".utf8)
        appendLittleEndian(&data, dataByteCount)

        for sample in samples {
            let clamped = max(-1.0, min(1.0, sample))
            let int16Sample = Int16((clamped * 32767.0).rounded())
            appendLittleEndian(&data, int16Sample)
        }
        return data
    }

    private static func appendLittleEndian<T: FixedWidthInteger>(_ data: inout Data, _ value: T) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { bytes in
            data.append(contentsOf: bytes)
        }
    }
}
