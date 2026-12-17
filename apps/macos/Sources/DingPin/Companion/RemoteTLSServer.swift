import DingPinCore
import Foundation
import Network

/// Single-port Dual-Socket TLS 1.3 streaming server supporting one active Control socket (JSON frames)
/// and one active Media socket (18-byte binary framed Annex-B H.264 + Cursor/Audio) with in-flight P-frame drop.
public final class RemoteTLSServer: @unchecked Sendable {
    public static let candidatePorts: [UInt16] = Array(47930...47939)

    private let identity: RemoteTLSIdentity
    private let advertiseBonjour: Bool
    private let preferredPort: UInt16?
    private let queue = DispatchQueue(label: "app.tally.remote.tls.server", qos: .userInteractive)
    private let stateLock = NSLock()

    private var listener: NWListener?
    private var activePort: UInt16 = 0
    private var isStopped = false
    private var allowTailscale = true
    private var expectedToken: String

    private var controlConnection: NWConnection?
    private var mediaConnection: NWConnection?
    private var pendingConnections: [UUID: NWConnection] = [:]

    private var isMediaSendInFlight = false
    private var pendingCriticalMediaPacket: Data?

    public var onClientActivity: (@Sendable (String) -> Void)?
    public var onControlConnected: (@Sendable (_ hello: RemoteConnectionHello, _ remoteIP: String) -> Void)?
    public var onMediaConnected: (@Sendable (_ hello: RemoteConnectionHello, _ remoteIP: String) -> Void)?
    public var onControlMessage: (@Sendable (RemoteControlClientMessage) async -> Void)?
    public var onControlDisconnected: (@Sendable () -> Void)?
    public var onMediaDisconnected: (@Sendable () -> Void)?

    public init(
        identity: RemoteTLSIdentity,
        initialToken: String,
        advertiseBonjour: Bool = true,
        preferredPort: UInt16? = nil
    ) {
        self.identity = identity
        self.expectedToken = initialToken
        self.advertiseBonjour = advertiseBonjour
        self.preferredPort = preferredPort
    }

    public func updateToken(_ newToken: String) {
        stateLock.withLock {
            expectedToken = newToken
        }
    }

    public func setAllowsTailscale(_ enabled: Bool) {
        stateLock.withLock {
            allowTailscale = enabled
        }
    }

    public func currentPort() -> UInt16 {
        stateLock.withLock { activePort }
    }

    public func hasControlClient() -> Bool {
        stateLock.withLock { controlConnection != nil }
    }

    public func hasMediaClient() -> Bool {
        stateLock.withLock { mediaConnection != nil }
    }

    public func start() async throws -> UInt16 {
        stop()
        stateLock.withLock {
            isStopped = false
        }

        if let preferredPort {
            let portObj: NWEndpoint.Port = preferredPort == 0
                ? .any
                : (NWEndpoint.Port(rawValue: preferredPort) ?? .any)
            let bound = try await bindListener(port: portObj)
            stateLock.withLock { activePort = bound }
            return bound
        }

        for candidate in Self.candidatePorts {
            guard let nwPort = NWEndpoint.Port(rawValue: candidate) else { continue }
            do {
                let bound = try await bindListener(port: nwPort)
                stateLock.withLock { activePort = bound }
                DiagnosticLogger.app.info("RemoteTLSServer listening on port \(bound)")
                return bound
            } catch {
                continue
            }
        }

        let fallback = try await bindListener(port: .any)
        stateLock.withLock { activePort = fallback }
        DiagnosticLogger.app.info("RemoteTLSServer listening on fallback port \(fallback)")
        return fallback
    }

    public func stop() {
        let toClose = stateLock.withLock { () -> (NWListener?, NWConnection?, NWConnection?, [NWConnection]) in
            isStopped = true
            let l = listener
            listener = nil
            activePort = 0
            let ctrl = controlConnection
            controlConnection = nil
            let media = mediaConnection
            mediaConnection = nil
            isMediaSendInFlight = false
            pendingCriticalMediaPacket = nil
            let pend = Array(pendingConnections.values)
            pendingConnections.removeAll()
            return (l, ctrl, media, pend)
        }

        toClose.1?.cancel()
        toClose.2?.cancel()
        for c in toClose.3 {
            c.cancel()
        }
        toClose.0?.cancel()
    }

    public func sendControlMessage(_ msg: RemoteControlServerMessage) {
        guard let packet = try? RemoteControlFrameCodec.encodeJSON(msg) else { return }
        let conn = stateLock.withLock { controlConnection }
        guard let conn else { return }
        conn.send(content: packet, completion: .contentProcessed { _ in })
    }

    /// Sends one 18-byte framed binary packet over the Media TLS socket.
    /// Drops non-critical P-frames immediately if a previous frame is still draining so lag never accumulates,
    /// while preserving critical SPS/PPS or IDR frames in a single-slot replacement buffer.
    @discardableResult
    public func sendMediaFrame(
        type: RemoteMediaFrameType,
        flags: RemoteMediaFrameFlags = [],
        seq: UInt32,
        ptsUs: UInt64,
        payload: Data
    ) -> Bool {
        let packet = RemoteMediaFrameHeader.pack(
            type: type,
            flags: flags,
            seq: seq,
            ptsUs: ptsUs,
            payload: payload
        )
        let isCritical = (type == .spsPps || type == .idrKeyframe)

        enum DispatchPlan {
            case noClient
            case dropPFrame
            case queuedCritical
            case sendNow(NWConnection, Data)
        }

        let plan: DispatchPlan = stateLock.withLock {
            guard let conn = mediaConnection, !isStopped else { return .noClient }
            if isMediaSendInFlight {
                if isCritical {
                    pendingCriticalMediaPacket = packet
                    return .queuedCritical
                }
                return .dropPFrame
            }
            isMediaSendInFlight = true
            return .sendNow(conn, packet)
        }

        switch plan {
        case .noClient, .dropPFrame:
            return false
        case .queuedCritical:
            return true
        case .sendNow(let conn, let bytes):
            transmitMediaPacket(bytes, over: conn)
            return true
        }
    }

    private func transmitMediaPacket(_ packet: Data, over connection: NWConnection) {
        connection.send(content: packet, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            let nextAction: (conn: NWConnection, data: Data)? = self.stateLock.withLock {
                if error != nil || self.mediaConnection !== connection || self.isStopped {
                    self.isMediaSendInFlight = false
                    self.pendingCriticalMediaPacket = nil
                    return nil
                }
                if let pending = self.pendingCriticalMediaPacket {
                    self.pendingCriticalMediaPacket = nil
                    return (connection, pending)
                }
                self.isMediaSendInFlight = false
                return nil
            }
            if let nextAction {
                self.transmitMediaPacket(nextAction.data, over: nextAction.conn)
            }
        })
    }

    private func bindListener(port: NWEndpoint.Port) async throws -> UInt16 {
        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        tcpOptions.enableKeepalive = true
        tcpOptions.keepaliveIdle = 10

        let params = NWParameters(tls: identity.makeTLSOptions(), tcp: tcpOptions)
        params.allowLocalEndpointReuse = true

        let newListener = try NWListener(using: params, on: port)
        if advertiseBonjour {
            let serviceName = Host.current().localizedName ?? "Tally Mac"
            newListener.service = NWListener.Service(name: serviceName, type: "_tally-remote._tcp")
        }

        return try await withCheckedThrowingContinuation { continuation in
            let resumeOnce = ResumeOnceState<UInt16>()

            newListener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    let bound = newListener.port?.rawValue ?? 0
                    if bound > 0 {
                        self?.stateLock.withLock {
                            self?.listener = newListener
                        }
                        resumeOnce.resume(returning: bound, continuation: continuation)
                    } else {
                        newListener.cancel()
                        resumeOnce.resume(
                            throwing: NSError(domain: "app.tally.remote.tls", code: -2, userInfo: nil),
                            continuation: continuation
                        )
                    }
                case .failed(let err):
                    newListener.cancel()
                    resumeOnce.resume(throwing: err, continuation: continuation)
                case .cancelled:
                    resumeOnce.resume(
                        throwing: CancellationError(),
                        continuation: continuation
                    )
                default:
                    break
                }
            }

            newListener.newConnectionHandler = { [weak self] conn in
                self?.handleIncomingConnection(conn)
            }

            newListener.start(queue: queue)
        }
    }

    private func handleIncomingConnection(_ connection: NWConnection) {
        let stopped = stateLock.withLock { isStopped }
        guard !stopped else {
            connection.cancel()
            return
        }

        let remoteIP = Self.extractRemoteIP(from: connection.endpoint)
        let tempID = UUID()
        stateLock.withLock {
            pendingConnections[tempID] = connection
        }

        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                guard let self else { return }
                if !self.stateLock.withLock({ self.allowTailscale }) && OpenUUBridge.isTailscaleConnection(connection) {
                    connection.cancel()
                }
            case .failed, .cancelled:
                self?.cleanupDisconnected(connection: connection, tempID: tempID)
            default:
                break
            }
        }

        // Enforce 10s handshake completion timeout
        queue.asyncAfter(deadline: .now() + 10.0) { [weak self] in
            guard let self else { return }
            let stillPending = self.stateLock.withLock { self.pendingConnections[tempID] != nil }
            if stillPending {
                self.stateLock.withLock { _ = self.pendingConnections.removeValue(forKey: tempID) }
                connection.cancel()
            }
        }

        connection.start(queue: queue)
        receiveHello(on: connection, tempID: tempID, remoteIP: remoteIP, decoder: RemoteControlFrameDecoder())
    }

    private func receiveHello(
        on connection: NWConnection,
        tempID: UUID,
        remoteIP: String,
        decoder: RemoteControlFrameDecoder
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            guard error == nil else {
                self.cleanupDisconnected(connection: connection, tempID: tempID)
                connection.cancel()
                return
            }

            var nextDecoder = decoder
            if let data, !data.isEmpty {
                do {
                    let frames = try nextDecoder.append(data)
                    if let firstFrame = frames.first {
                        guard let hello = try? JSONDecoder().decode(RemoteConnectionHello.self, from: firstFrame) else {
                            self.sendErrorAndClose(connection: connection, tempID: tempID, message: "无效握手消息")
                            return
                        }
                        let tokenMatches = self.stateLock.withLock {
                            CompanionSecurityToken.constantTimeEqual(hello.token, self.expectedToken)
                        }
                        guard tokenMatches else {
                            self.sendErrorAndClose(connection: connection, tempID: tempID, message: "配对令牌验证失败")
                            return
                        }

                        self.acceptAuthenticatedClient(
                            connection: connection,
                            tempID: tempID,
                            hello: hello,
                            remoteIP: remoteIP,
                            extraPayloads: Array(frames.dropFirst()),
                            remainingDecoder: nextDecoder
                        )
                        return
                    }
                } catch {
                    self.sendErrorAndClose(connection: connection, tempID: tempID, message: "控制帧格式错误")
                    return
                }
            }

            if isComplete {
                self.cleanupDisconnected(connection: connection, tempID: tempID)
                connection.cancel()
                return
            }

            self.receiveHello(on: connection, tempID: tempID, remoteIP: remoteIP, decoder: nextDecoder)
        }
    }

    private func sendErrorAndClose(connection: NWConnection, tempID: UUID, message: String) {
        cleanupDisconnected(connection: connection, tempID: tempID)
        let errMsg = RemoteControlServerMessage(type: "error", ok: false, message: message, code: "auth_failed")
        if let packet = try? RemoteControlFrameCodec.encodeJSON(errMsg) {
            connection.send(content: packet, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                connection.cancel()
            })
        } else {
            connection.cancel()
        }
    }

    private func acceptAuthenticatedClient(
        connection: NWConnection,
        tempID: UUID,
        hello: RemoteConnectionHello,
        remoteIP: String,
        extraPayloads: [Data],
        remainingDecoder: RemoteControlFrameDecoder
    ) {
        switch hello.role.lowercased() {
        case "control":
            let previousCtrl = stateLock.withLock { () -> NWConnection? in
                _ = pendingConnections.removeValue(forKey: tempID)
                let old = controlConnection
                controlConnection = connection
                return old
            }
            previousCtrl?.cancel()
            onClientActivity?(remoteIP)
            onControlConnected?(hello, remoteIP)
            dispatchControlPayloads(extraPayloads)
            receiveControlLoop(on: connection, decoder: remainingDecoder, remoteIP: remoteIP)

        case "media":
            let previousMedia = stateLock.withLock { () -> NWConnection? in
                _ = pendingConnections.removeValue(forKey: tempID)
                let old = mediaConnection
                mediaConnection = connection
                isMediaSendInFlight = false
                pendingCriticalMediaPacket = nil
                return old
            }
            previousMedia?.cancel()
            onClientActivity?(remoteIP)
            onMediaConnected?(hello, remoteIP)
            drainMediaInbound(on: connection)

        default:
            sendErrorAndClose(connection: connection, tempID: tempID, message: "不支持的连接通道角色: \(hello.role)")
        }
    }

    private func dispatchControlPayloads(_ payloads: [Data]) {
        guard !payloads.isEmpty, let handler = onControlMessage else { return }
        for payload in payloads {
            guard let msg = try? JSONDecoder().decode(RemoteControlClientMessage.self, from: payload) else {
                continue
            }
            Task {
                await handler(msg)
            }
        }
    }

    private func receiveControlLoop(
        on connection: NWConnection,
        decoder: RemoteControlFrameDecoder,
        remoteIP: String
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var nextDecoder = decoder
            if let data, !data.isEmpty {
                self.onClientActivity?(remoteIP)
                do {
                    let payloads = try nextDecoder.append(data)
                    self.dispatchControlPayloads(payloads)
                } catch {
                    self.cleanupDisconnected(connection: connection, tempID: nil)
                    connection.cancel()
                    return
                }
            }
            if isComplete || error != nil {
                self.cleanupDisconnected(connection: connection, tempID: nil)
                connection.cancel()
                return
            }
            self.receiveControlLoop(on: connection, decoder: nextDecoder, remoteIP: remoteIP)
        }
    }

    private func drainMediaInbound(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] _, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            if isComplete || error != nil {
                self.cleanupDisconnected(connection: connection, tempID: nil)
                connection.cancel()
                return
            }
            self.drainMediaInbound(on: connection)
        }
    }

    private func cleanupDisconnected(connection: NWConnection, tempID: UUID?) {
        let lost = stateLock.withLock {
            if let tempID {
                _ = pendingConnections.removeValue(forKey: tempID)
            }
            var lostControl = false
            if controlConnection === connection {
                controlConnection = nil
                lostControl = true
            }
            let lostMedia = mediaConnection === connection
            if lostMedia {
                mediaConnection = nil
                isMediaSendInFlight = false
                pendingCriticalMediaPacket = nil
            }
            return (control: lostControl, media: lostMedia)
        }
        if lost.control { onControlDisconnected?() }
        if lost.media { onMediaDisconnected?() }
    }

    private static func extractRemoteIP(from endpoint: NWEndpoint) -> String {
        switch endpoint {
        case .hostPort(let host, _):
            switch host {
            case .ipv4(let addr):
                return addr.debugDescription
            case .ipv6(let addr):
                return addr.debugDescription
            case .name(let name, _):
                return name
            @unknown default:
                return "unknown"
            }
        default:
            return "unknown"
        }
    }

    private final class ResumeOnceState<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false

        func resume(returning value: T, continuation: CheckedContinuation<T, Error>) {
            let shouldResume = lock.withLock { () -> Bool in
                guard !finished else { return false }
                finished = true
                return true
            }
            if shouldResume {
                continuation.resume(returning: value)
            }
        }

        func resume(throwing error: Error, continuation: CheckedContinuation<T, Error>) {
            let shouldResume = lock.withLock { () -> Bool in
                guard !finished else { return false }
                finished = true
                return true
            }
            if shouldResume {
                continuation.resume(throwing: error)
            }
        }
    }
}
