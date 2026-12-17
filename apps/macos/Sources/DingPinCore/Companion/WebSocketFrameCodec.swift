import CryptoKit
import Foundation

public enum WebSocketOpcode: UInt8, Sendable, Equatable {
    case continuation = 0x0
    case text = 0x1
    case binary = 0x2
    case close = 0x8
    case ping = 0x9
    case pong = 0xA
}

public struct WebSocketFrame: Sendable, Equatable {
    public let fin: Bool
    public let opcode: WebSocketOpcode
    public let payload: Data

    public init(fin: Bool, opcode: WebSocketOpcode, payload: Data) {
        self.fin = fin
        self.opcode = opcode
        self.payload = payload
    }
}

public enum WebSocketHandshake {
    public static let guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

    public static func acceptKey(for clientKey: String) -> String {
        let normalized = clientKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let input = Data((normalized + guid).utf8)
        let digest = Insecure.SHA1.hash(data: input)
        return Data(digest).base64EncodedString()
    }
}

public enum WebSocketFrameCodecError: Error, Equatable {
    case frameTooLarge
    case unsupportedOpcode(UInt8)
    case unmaskedClientFrame
}

/// Pure RFC 6455 WebSocket frame encoder/decoder safe for arbitrary `Data` slices and partial reads.
public enum WebSocketFrameCodec {
    public static func decodeFrames(
        from buffer: inout Data,
        requireMasked: Bool = true,
        maxPayloadBytes: Int = 1_048_576
    ) throws -> [WebSocketFrame] {
        var frames: [WebSocketFrame] = []

        while true {
            let totalCount = buffer.count
            guard totalCount >= 2 else { break }

            let base = buffer.startIndex
            let b0 = buffer[base]
            let b1 = buffer[base + 1]

            let fin = (b0 & 0x80) != 0
            let rawOpcode = b0 & 0x0F
            guard let opcode = WebSocketOpcode(rawValue: rawOpcode) else {
                throw WebSocketFrameCodecError.unsupportedOpcode(rawOpcode)
            }

            let isMasked = (b1 & 0x80) != 0
            if requireMasked && !isMasked {
                throw WebSocketFrameCodecError.unmaskedClientFrame
            }

            var headerLen = 2
            let len7 = Int(b1 & 0x7F)
            let payloadLength: Int

            if len7 < 126 {
                payloadLength = len7
            } else if len7 == 126 {
                guard totalCount >= 4 else { break }
                let hi = UInt16(buffer[base + 2]) << 8
                let lo = UInt16(buffer[base + 3])
                payloadLength = Int(hi | lo)
                headerLen += 2
            } else {
                guard totalCount >= 10 else { break }
                var len64: UInt64 = 0
                for i in 0..<8 {
                    len64 = (len64 << 8) | UInt64(buffer[base + 2 + i])
                }
                if len64 > UInt64(maxPayloadBytes) {
                    throw WebSocketFrameCodecError.frameTooLarge
                }
                payloadLength = Int(len64)
                headerLen += 8
            }

            if payloadLength > maxPayloadBytes {
                throw WebSocketFrameCodecError.frameTooLarge
            }

            let maskBytesLen = isMasked ? 4 : 0
            let fullFrameBytes = headerLen + maskBytesLen + payloadLength
            guard totalCount >= fullFrameBytes else { break }

            let payloadStart = base + headerLen + maskBytesLen
            var payload = Data(buffer[payloadStart..<(payloadStart + payloadLength)])

            if isMasked {
                let maskOffset = base + headerLen
                let m0 = buffer[maskOffset]
                let m1 = buffer[maskOffset + 1]
                let m2 = buffer[maskOffset + 2]
                let m3 = buffer[maskOffset + 3]
                payload.withUnsafeMutableBytes { rawBuf in
                    guard let ptr = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return }
                    for i in 0..<payloadLength {
                        switch i & 3 {
                        case 0: ptr[i] ^= m0
                        case 1: ptr[i] ^= m1
                        case 2: ptr[i] ^= m2
                        default: ptr[i] ^= m3
                        }
                    }
                }
            }

            buffer.removeFirst(fullFrameBytes)
            frames.append(WebSocketFrame(fin: fin, opcode: opcode, payload: payload))
        }

        return frames
    }

    public static func encodeServerFrame(
        opcode: WebSocketOpcode,
        payload: Data,
        fin: Bool = true
    ) -> Data {
        var out = Data()
        let firstByte: UInt8 = (fin ? 0x80 : 0x00) | (opcode.rawValue & 0x0F)
        out.append(firstByte)

        let count = payload.count
        if count < 126 {
            out.append(UInt8(count))
        } else if count <= Int(UInt16.max) {
            out.append(126)
            var len16 = UInt16(count).bigEndian
            withUnsafeBytes(of: &len16) { out.append(contentsOf: $0) }
        } else {
            out.append(127)
            var len64 = UInt64(count).bigEndian
            withUnsafeBytes(of: &len64) { out.append(contentsOf: $0) }
        }

        out.append(payload)
        return out
    }
}
