import CoreMedia
import CoreVideo
import CryptoKit
import DingPinCore
import Foundation
import Network
import Security

/// Headless end-to-end self-test verifying `RemoteTLSIdentity` (PKCS#12 in-memory import),
/// `RemoteTLSServer` (Control + Media Dual-Socket TLS 1.3 handshake with SPKI/DER pinning),
/// and `VideoToolboxH264Encoder` emitting valid Annex-B SPS/PPS + IDR + P-frame over TLS.
enum RemotePipelineSelfTest {
    static func runAndExit() {
        // AppKit owns the main run loop, including during verification.
        Task.detached(priority: .userInitiated) {
            do {
                let report = try await executeVerification()
                print(report)
                fflush(stdout)
                exit(0)
            } catch {
                fputs("VERIFY_REMOTE_PIPELINE_FAILED: \(error.localizedDescription)\n", stderr)
                fflush(stderr)
                exit(1)
            }
        }
    }

    private static func executeVerification() async throws -> String {
        let identity = try RemoteTLSIdentity.loadOrCreate()
        let token = "verify-\(UUID().uuidString)"
        let server = RemoteTLSServer(
            identity: identity,
            initialToken: token,
            advertiseBonjour: false,
            preferredPort: 0
        )
        let encoder = VideoToolboxH264Encoder(targetBitrateBps: 2_000_000, targetFPS: 30)
        defer {
            encoder.invalidate()
            server.stop()
        }

        let tracker = MediaSendTracker()
        encoder.setEncodedPacketHandler { isKeyframe, ptsUs, annexB, cfg in
            let seqBase = tracker.nextSeq(hasConfig: cfg != nil)
            if let cSeq = seqBase.cfgSeq, let cfg, !cfg.isEmpty {
                _ = server.sendMediaFrame(type: .spsPps, flags: [], seq: cSeq, ptsUs: ptsUs, payload: cfg)
            }
            _ = server.sendMediaFrame(
                type: isKeyframe ? .idrKeyframe : .pFrame,
                flags: isKeyframe ? [.keyframe] : [],
                seq: seqBase.frameSeq,
                ptsUs: ptsUs,
                payload: annexB
            )
        }

        let controlPingReceived = PingWaiter()
        server.onControlMessage = { msg in
            if msg.type == "ping" {
                controlPingReceived.markSeen()
                server.sendControlMessage(RemoteControlServerMessage(type: "pong", ok: true, clientTimeMs: msg.clientTimeMs))
            }
        }

        let port = try await server.start()

        // Connect loopback Control TLS client + Media TLS client verifying exact certificate fingerprint
        let clientQueue = DispatchQueue(label: "app.tally.verify.client", qos: .userInitiated)
        let expectedFP = identity.fingerprintSHA256Hex
        let controlConn = try await connectPinnedTLSClient(port: port, expectedFingerprintHex: expectedFP, queue: clientQueue)
        let mediaConn = try await connectPinnedTLSClient(port: port, expectedFingerprintHex: expectedFP, queue: clientQueue)
        defer {
            controlConn.cancel()
            mediaConn.cancel()
        }

        let controlHello = try RemoteControlFrameCodec.encodeJSON(RemoteConnectionHello(role: "control", token: token))
        let mediaHello = try RemoteControlFrameCodec.encodeJSON(RemoteConnectionHello(role: "media", token: token))
        try await sendAll(controlHello, on: controlConn)
        try await sendAll(mediaHello, on: mediaConn)

        // Wait briefly for server hello acceptance, then verify control round-trip ping/pong
        let pingBytes = try RemoteControlFrameCodec.encodeJSON(RemoteControlClientMessage(type: "ping", clientTimeMs: 12345))
        try await sendAll(pingBytes, on: controlConn)
        let pongJSON = try await receiveControlFrame(on: controlConn)
        let pong = try JSONDecoder().decode(RemoteControlServerMessage.self, from: pongJSON)
        guard pong.type == "pong" && pong.clientTimeMs == 12345 && controlPingReceived.wasSeen else {
            throw NSError(domain: "app.tally.verify", code: -10, userInfo: [NSLocalizedDescriptionKey: "Control TLS ping/pong mismatch"])
        }

        // Encode 3 synthetic 320x240 BGRA CVPixelBuffer frames through VideoToolbox
        for idx in 0..<3 {
            let pb = try makeSyntheticBGRAFrame(width: 320, height: 240, fillByte: UInt8(40 + idx * 50))
            encoder.encode(pixelBuffer: pb, presentationTimeStamp: CMTime(value: Int64(idx), timescale: 30))
            try await Task.sleep(for: .milliseconds(35))
        }

        let frames = try await receiveMediaFrames(on: mediaConn, minimumCount: 3, timeoutSeconds: 4.0)
        guard let cfgFrame = frames.first(where: { $0.header.type == .spsPps }),
              let idrFrame = frames.first(where: { $0.header.type == .idrKeyframe })
        else {
            throw NSError(domain: "app.tally.verify", code: -11, userInfo: [NSLocalizedDescriptionKey: "Missing SPS/PPS or IDR H.264 frame"])
        }

        let annexBStart = Data([0x00, 0x00, 0x00, 0x01])
        guard cfgFrame.payload.starts(with: annexBStart), idrFrame.payload.starts(with: annexBStart) else {
            throw NSError(domain: "app.tally.verify", code: -12, userInfo: [NSLocalizedDescriptionKey: "H.264 payload missing Annex-B 00 00 00 01 prefix"])
        }

        let pFrameBytes = frames.first(where: { $0.header.type == .pFrame })?.payload.count ?? 0
        return "VERIFY_REMOTE_PIPELINE_OK port=\(port) fp=\(expectedFP.prefix(16)) configBytes=\(cfgFrame.payload.count) idrBytes=\(idrFrame.payload.count) pFrameBytes=\(pFrameBytes) totalMediaFrames=\(frames.count)"
    }

    private static func connectPinnedTLSClient(
        port: UInt16,
        expectedFingerprintHex: String,
        queue: DispatchQueue
    ) async throws -> NWConnection {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
            let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
            let chain = SecTrustCopyCertificateChain(secTrust) as? [SecCertificate]
            guard let leaf = chain?.first else {
                complete(false)
                return
            }
            let der = SecCertificateCopyData(leaf) as Data
            let fp = RemotePairURI.sha256Hex(of: der)
            complete(fp == expectedFingerprintHex.lowercased())
        }, queue)

        let conn = NWConnection(
            host: .ipv4(IPv4Address("127.0.0.1")!),
            port: NWEndpoint.Port(rawValue: port)!,
            using: NWParameters(tls: tls, tcp: tcp)
        )

        return try await withCheckedThrowingContinuation { continuation in
            let once = OnceFlag()
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.claim() {
                        continuation.resume(returning: conn)
                    }
                case .failed(let err):
                    if once.claim() {
                        continuation.resume(throwing: err)
                    }
                case .cancelled:
                    if once.claim() {
                        continuation.resume(throwing: CancellationError())
                    }
                default:
                    break
                }
            }
            conn.start(queue: queue)
        }
    }

    private static func sendAll(_ data: Data, on connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { err in
                if let err {
                    cont.resume(throwing: err)
                } else {
                    cont.resume()
                }
            })
        }
    }

    private static func receiveControlFrame(on connection: NWConnection) async throws -> Data {
        var decoder = RemoteControlFrameDecoder()
        for _ in 0..<20 {
            let chunk: Data = try await withCheckedThrowingContinuation { cont in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, _, err in
                    if let err {
                        cont.resume(throwing: err)
                    } else {
                        cont.resume(returning: data ?? Data())
                    }
                }
            }
            if !chunk.isEmpty {
                let payloads = try decoder.append(chunk)
                if let first = payloads.first {
                    return first
                }
            }
        }
        throw NSError(domain: "app.tally.verify", code: -13, userInfo: [NSLocalizedDescriptionKey: "Timed out waiting for control frame"])
    }

    private static func receiveMediaFrames(
        on connection: NWConnection,
        minimumCount: Int,
        timeoutSeconds: Double
    ) async throws -> [(header: RemoteMediaFrameHeader, payload: Data)] {
        var decoder = RemoteMediaFrameDecoder()
        var collected: [(header: RemoteMediaFrameHeader, payload: Data)] = []
        let deadline = Date().addingTimeInterval(timeoutSeconds)

        while collected.count < minimumCount && Date() < deadline {
            let chunk: Data = try await withCheckedThrowingContinuation { cont in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, err in
                    if let err {
                        cont.resume(throwing: err)
                    } else if isComplete && (data == nil || data?.isEmpty == true) {
                        cont.resume(throwing: EOFError())
                    } else {
                        cont.resume(returning: data ?? Data())
                    }
                }
            }
            if !chunk.isEmpty {
                let parsed = try decoder.append(chunk)
                collected.append(contentsOf: parsed)
            }
        }
        return collected
    }

    private static func makeSyntheticBGRAFrame(width: Int, height: Int, fillByte: UInt8) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let pb = pixelBuffer else {
            throw NSError(domain: "app.tally.verify", code: Int(status), userInfo: nil)
        }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        if let base = CVPixelBufferGetBaseAddress(pb) {
            let bytesPerRow = CVPixelBufferGetBytesPerRow(pb)
            memset(base, Int32(fillByte), bytesPerRow * height)
        }
        return pb
    }

    private struct EOFError: Error {}

    private final class OnceFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var claimed = false
        func claim() -> Bool {
            lock.withLock {
                guard !claimed else { return false }
                claimed = true
                return true
            }
        }
    }

    private final class PingWaiter: @unchecked Sendable {
        private let lock = NSLock()
        private var seen = false
        func markSeen() { lock.withLock { seen = true } }
        var wasSeen: Bool { lock.withLock { seen } }
    }

    private final class MediaSendTracker: @unchecked Sendable {
        private let lock = NSLock()
        private var seq: UInt32 = 0
        func nextSeq(hasConfig: Bool) -> (cfgSeq: UInt32?, frameSeq: UInt32) {
            lock.withLock {
                var cSeq: UInt32?
                if hasConfig {
                    seq &+= 1
                    cSeq = seq
                }
                seq &+= 1
                return (cSeq, seq)
            }
        }
    }
}
