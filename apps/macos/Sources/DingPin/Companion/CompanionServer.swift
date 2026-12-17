import DingPinCore
import Foundation
import Network

public struct CompanionHTTPRequest: Sendable {
    public let method: String
    public let path: String
    public let query: [String: String]
    public let headers: [String: String]
    public let body: Data
    public let remoteIP: String
}

public struct CompanionHTTPResponse: Sendable {
    public let statusCode: Int
    public let statusText: String
    public let contentType: String
    public let body: Data
    public let extraHeaders: [String: String]

    public init(
        statusCode: Int,
        statusText: String = "OK",
        contentType: String = "application/json; charset=utf-8",
        body: Data = Data(),
        extraHeaders: [String: String] = [:]
    ) {
        self.statusCode = statusCode
        self.statusText = statusText
        self.contentType = contentType
        self.body = body
        self.extraHeaders = extraHeaders
    }

    public static func json<T: Encodable>(_ value: T, statusCode: Int = 200) -> CompanionHTTPResponse {
        let encoder = JSONEncoder()
        let data = (try? encoder.encode(value)) ?? Data("{}".utf8)
        return CompanionHTTPResponse(
            statusCode: statusCode,
            statusText: statusCode == 200 ? "OK" : "Error",
            contentType: "application/json; charset=utf-8",
            body: data
        )
    }

    public static func text(_ text: String, statusCode: Int = 200, statusText: String = "OK") -> CompanionHTTPResponse {
        CompanionHTTPResponse(
            statusCode: statusCode,
            statusText: statusText,
            contentType: "text/plain; charset=utf-8",
            body: Data(text.utf8)
        )
    }
}

/// Thread-safe RFC 6455 WebSocket session running on an upgraded `NWConnection`.
public final class CompanionWebSocketConnection: @unchecked Sendable {
    public let id = UUID()
    public let remoteIP: String

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var readBuffer = Data()
    private var fragmentedOpcode: WebSocketOpcode?
    private var fragmentedPayload = Data()
    private var inFlightBinaryCount = 0
    private var isClosed = false
    private var textHandler: (@Sendable (String) -> Void)?
    private var closeHandler: (@Sendable () -> Void)?

    init(connection: NWConnection, remoteIP: String, queue: DispatchQueue, initialBuffer: Data = Data()) {
        self.connection = connection
        self.remoteIP = remoteIP
        self.queue = queue
        self.readBuffer = initialBuffer
    }

    public func configureHandlers(
        onText: @escaping @Sendable (String) -> Void,
        onClose: @escaping @Sendable () -> Void
    ) {
        lock.withLock {
            self.textHandler = onText
            self.closeHandler = onClose
        }
    }

    public func startReceiving() {
        processBufferedFrames()
        receiveNextChunk()
    }

    public func sendText(_ text: String) {
        let packet = WebSocketFrameCodec.encodeServerFrame(opcode: .text, payload: Data(text.utf8))
        let canSend = lock.withLock { !isClosed }
        guard canSend else { return }
        connection.send(content: packet, completion: .contentProcessed { [weak self] error in
            if error != nil {
                self?.close()
            }
        })
    }

    /// Sends a binary frame only when no previous binary send is still in flight (prevents latency queue build-up).
    public func trySendBinaryIfIdle(_ data: Data) -> Bool {
        let packet = WebSocketFrameCodec.encodeServerFrame(opcode: .binary, payload: data)
        let allowed = lock.withLock { () -> Bool in
            guard !isClosed, inFlightBinaryCount == 0 else { return false }
            inFlightBinaryCount += 1
            return true
        }
        guard allowed else { return false }
        connection.send(content: packet, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            self.lock.withLock {
                self.inFlightBinaryCount = max(0, self.inFlightBinaryCount - 1)
            }
            if error != nil {
                self.close()
            }
        })
        return true
    }

    public func close() {
        let handler: (@Sendable () -> Void)? = lock.withLock {
            guard !isClosed else { return nil }
            isClosed = true
            let h = closeHandler
            closeHandler = nil
            textHandler = nil
            return h
        }
        guard handler != nil else { return }
        connection.cancel()
        handler?()
    }

    private func receiveNextChunk() {
        let closed = lock.withLock { isClosed }
        guard !closed else { return }

        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if error != nil {
                self.close()
                return
            }
            if let data, !data.isEmpty {
                self.lock.withLock {
                    self.readBuffer.append(data)
                }
                self.processBufferedFrames()
            }
            if isComplete {
                self.close()
                return
            }
            self.receiveNextChunk()
        }
    }

    private func processBufferedFrames() {
        let frames: [WebSocketFrame]
        do {
            frames = try lock.withLock {
                try WebSocketFrameCodec.decodeFrames(from: &readBuffer, requireMasked: true)
            }
        } catch {
            close()
            return
        }

        for frame in frames {
            switch frame.opcode {
            case .ping:
                let pong = WebSocketFrameCodec.encodeServerFrame(opcode: .pong, payload: frame.payload)
                let alive = lock.withLock { !isClosed }
                if alive {
                    connection.send(content: pong, completion: .contentProcessed { _ in })
                }

            case .pong:
                break

            case .close:
                let closePacket = WebSocketFrameCodec.encodeServerFrame(opcode: .close, payload: Data())
                connection.send(content: closePacket, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in
                    self?.close()
                })
                return

            case .text, .binary:
                if frame.fin {
                    if frame.opcode == .text, let text = String(data: frame.payload, encoding: .utf8) {
                        let cb = lock.withLock { textHandler }
                        cb?(text)
                    }
                } else {
                    lock.withLock {
                        fragmentedOpcode = frame.opcode
                        fragmentedPayload = frame.payload
                    }
                }

            case .continuation:
                let assembledText: String? = lock.withLock {
                    guard fragmentedOpcode != nil else { return nil }
                    fragmentedPayload.append(frame.payload)
                    guard frame.fin else { return nil }
                    let op = fragmentedOpcode
                    let data = fragmentedPayload
                    fragmentedOpcode = nil
                    fragmentedPayload = Data()
                    return op == .text ? String(data: data, encoding: .utf8) : nil
                }
                if let assembledText {
                    let cb = lock.withLock { textHandler }
                    cb?(assembledText)
                }
            }
        }
    }
}

/// Lightweight local `NWListener` HTTP/1.1 + RFC 6455 WebSocket server hosting the zero-install mobile companion app.
public final class CompanionServer: @unchecked Sendable {
    public static let candidatePorts: [UInt16] = Array(47920...47929)

    private let queue = DispatchQueue(label: "app.tally.companion.server", qos: .userInitiated)
    private let stateLock = NSLock()
    private var listener: NWListener?
    private var activePort: UInt16 = 0
    private var rateLimiter = CompanionRateLimiter(perSecond: 120.0, burst: 240.0)
    private var isStopped = false
    private var allowTailscale = true
    private var activeWebSockets: [UUID: CompanionWebSocketConnection] = [:]

    public var requestHandler: (@Sendable (CompanionHTTPRequest) async -> CompanionHTTPResponse)?
    public var webSocketUpgradeHandler: (@Sendable (CompanionHTTPRequest, CompanionWebSocketConnection) async -> CompanionHTTPResponse?)?
    public var onActivity: (@Sendable (String) -> Void)?

    public init() {}

    public func setAllowsTailscale(_ enabled: Bool) {
        stateLock.withLock {
            allowTailscale = enabled
        }
    }

    public func start() async throws -> UInt16 {
        stop()

        stateLock.withLock {
            isStopped = false
        }

        for candidate in Self.candidatePorts {
            do {
                let boundPort = try await bindListener(portValue: candidate)
                stateLock.withLock {
                    activePort = boundPort
                }
                DiagnosticLogger.app.info("CompanionServer listening on port \(boundPort)")
                return boundPort
            } catch {
                continue
            }
        }
        throw NSError(
            domain: "app.tally.companion",
            code: -1,
            userInfo: [NSLocalizedDescriptionKey: "端口 47920–47929 均被占用"]
        )
    }

    public func stop() {
        let (toCancel, socketsToClose) = stateLock.withLock { () -> (NWListener?, [CompanionWebSocketConnection]) in
            isStopped = true
            let current = listener
            listener = nil
            activePort = 0
            let sockets = Array(activeWebSockets.values)
            activeWebSockets.removeAll()
            return (current, sockets)
        }
        for ws in socketsToClose {
            ws.close()
        }
        toCancel?.cancel()
    }

    public func unregisterWebSocket(id: UUID) {
        stateLock.withLock {
            _ = activeWebSockets.removeValue(forKey: id)
        }
    }

    public func currentPort() -> UInt16 {
        stateLock.withLock { activePort }
    }

    private func bindListener(portValue: UInt16) async throws -> UInt16 {
        guard let nwPort = NWEndpoint.Port(rawValue: portValue) else {
            throw NSError(domain: "app.tally.companion", code: -2, userInfo: nil)
        }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let newListener = try NWListener(using: params, on: nwPort)

        return try await withCheckedThrowingContinuation { continuation in
            final class ResumeGate: @unchecked Sendable {
                private let lock = NSLock()
                private var done = false
                func claim() -> Bool {
                    lock.lock()
                    defer { lock.unlock() }
                    if done { return false }
                    done = true
                    return true
                }
            }
            let gate = ResumeGate()

            newListener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if gate.claim() {
                        self?.stateLock.withLock {
                            self?.listener = newListener
                        }
                        continuation.resume(returning: newListener.port?.rawValue ?? portValue)
                    }
                case .failed(let error):
                    newListener.cancel()
                    if gate.claim() {
                        continuation.resume(throwing: error)
                    }
                case .cancelled:
                    if gate.claim() {
                        continuation.resume(throwing: CancellationError())
                    }
                default:
                    break
                }
            }

            newListener.newConnectionHandler = { [weak self] conn in
                self?.handleNewConnection(conn)
            }

            newListener.start(queue: self.queue)
        }
    }

    private func handleNewConnection(_ connection: NWConnection) {
        let stopped = stateLock.withLock { isStopped }
        if stopped {
            connection.cancel()
            return
        }

        let remoteIP = extractRemoteIP(from: connection.endpoint)

        let allowed = stateLock.withLock {
            rateLimiter.allow(key: remoteIP, now: ProcessInfo.processInfo.systemUptime)
        }
        connection.start(queue: queue)
        guard allowed else {
            sendResponse(
                CompanionHTTPResponse.text("Too Many Requests", statusCode: 429, statusText: "Too Many Requests"),
                over: connection
            )
            return
        }

        receiveFullHTTPRequest(on: connection, accumulated: Data(), remoteIP: remoteIP)
    }

    private func receiveFullHTTPRequest(
        on connection: NWConnection,
        accumulated: Data,
        remoteIP: String
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            if let error {
                DiagnosticLogger.app.debug("Companion connection read error: \(error.localizedDescription)")
                connection.cancel()
                return
            }

            var buffer = accumulated
            if let data {
                buffer.append(data)
            }

            if buffer.count > 512_000 {
                self.sendResponse(
                    CompanionHTTPResponse.text("Payload Too Large", statusCode: 413, statusText: "Payload Too Large"),
                    over: connection
                )
                return
            }

            if let (parsed, trailingBytes) = Self.tryParseHTTPRequestAndTrailing(from: buffer, remoteIP: remoteIP) {
                guard self.stateLock.withLock({ self.allowTailscale }) || !OpenUUBridge.isTailscaleConnection(connection) else {
                    connection.cancel()
                    return
                }
                self.onActivity?(remoteIP)

                let isWSUpgrade = parsed.headers["upgrade"]?.lowercased() == "websocket"
                if isWSUpgrade,
                   let clientKey = parsed.headers["sec-websocket-key"],
                   !clientKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   let wsHandler = self.webSocketUpgradeHandler {
                    let wsConn = CompanionWebSocketConnection(
                        connection: connection,
                        remoteIP: remoteIP,
                        queue: self.queue,
                        initialBuffer: trailingBytes
                    )
                    Task {
                        if let rejection = await wsHandler(parsed, wsConn) {
                            self.sendResponse(rejection, over: connection)
                            return
                        }
                        self.stateLock.withLock {
                            self.activeWebSockets[wsConn.id] = wsConn
                        }
                        let acceptKey = WebSocketHandshake.acceptKey(for: clientKey)
                        let handshake = [
                            "HTTP/1.1 101 Switching Protocols",
                            "Upgrade: websocket",
                            "Connection: Upgrade",
                            "Sec-WebSocket-Accept: \(acceptKey)"
                        ].joined(separator: "\r\n") + "\r\n\r\n"

                        connection.send(content: Data(handshake.utf8), completion: .contentProcessed { sendErr in
                            if sendErr != nil {
                                self.unregisterWebSocket(id: wsConn.id)
                                wsConn.close()
                                return
                            }
                            wsConn.startReceiving()
                        })
                    }
                    return
                }

                let handler = self.requestHandler
                Task {
                    let response: CompanionHTTPResponse
                    if let handler {
                        response = await handler(parsed)
                    } else {
                        response = CompanionHTTPResponse.text("Not Ready", statusCode: 503, statusText: "Service Unavailable")
                    }
                    self.sendResponse(response, over: connection)
                }
                return
            }

            if isComplete {
                connection.cancel()
                return
            }

            self.receiveFullHTTPRequest(on: connection, accumulated: buffer, remoteIP: remoteIP)
        }
    }

    private func sendResponse(_ response: CompanionHTTPResponse, over connection: NWConnection) {
        var headerLines = [
            "HTTP/1.1 \(response.statusCode) \(response.statusText)",
            "Content-Type: \(response.contentType)",
            "Content-Length: \(response.body.count)",
            "Cache-Control: no-store, no-cache, must-revalidate",
            "Connection: close",
            "X-Content-Type-Options: nosniff"
        ]
        for (k, v) in response.extraHeaders {
            headerLines.append("\(k): \(v)")
        }
        let headerString = headerLines.joined(separator: "\r\n") + "\r\n\r\n"
        var payload = Data(headerString.utf8)
        payload.append(response.body)

        let drainTimeoutSeconds: Double = response.body.count > 512 * 1024 ? 15.0 : 3.0
        connection.send(
            content: payload,
            contentContext: .finalMessage,
            isComplete: true,
            completion: .contentProcessed { [weak self] sendError in
                if sendError != nil {
                    connection.cancel()
                    return
                }
                self?.gracefullyCloseAfterFlush(connection, timeoutSeconds: drainTimeoutSeconds)
            }
        )
    }

    private func gracefullyCloseAfterFlush(_ connection: NWConnection, timeoutSeconds: Double) {
        let gate = GracefulCloseGate(connection: connection)
        queue.asyncAfter(deadline: .now() + timeoutSeconds) {
            gate.closeOnce()
        }
        waitForPeerFIN(on: connection, gate: gate)
    }

    private func waitForPeerFIN(on connection: NWConnection, gate: GracefulCloseGate) {
        guard !gate.isClosed else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] _, _, isComplete, error in
            if isComplete || error != nil {
                gate.closeOnce()
                return
            }
            self?.waitForPeerFIN(on: connection, gate: gate)
        }
    }

    private final class GracefulCloseGate: @unchecked Sendable {
        private let lock = NSLock()
        private let connection: NWConnection
        private var closed = false

        init(connection: NWConnection) {
            self.connection = connection
        }

        var isClosed: Bool {
            lock.withLock { closed }
        }

        func closeOnce() {
            let shouldCancel = lock.withLock { () -> Bool in
                guard !closed else { return false }
                closed = true
                return true
            }
            if shouldCancel {
                connection.cancel()
            }
        }
    }

    private func extractRemoteIP(from endpoint: NWEndpoint) -> String {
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

    private static func tryParseHTTPRequestAndTrailing(
        from data: Data,
        remoteIP: String
    ) -> (CompanionHTTPRequest, Data)? {
        let separator = Data("\r\n\r\n".utf8)
        guard let headerRange = data.range(of: separator) else {
            return nil
        }

        let headerData = data[..<headerRange.lowerBound]
        guard let headerText = String(data: headerData, encoding: .utf8) else {
            return nil
        }

        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            return nil
        }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else {
            return nil
        }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }

        let contentLength = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = headerRange.upperBound
        let availableBody = data.count - bodyStart
        guard availableBody >= contentLength else {
            return nil
        }

        let bodyEnd = bodyStart + contentLength
        let body = contentLength > 0 ? data.subdata(in: bodyStart..<bodyEnd) : Data()
        let trailing = bodyEnd < data.count ? Data(data[bodyEnd...]) : Data()

        let components = URLComponents(string: "http://localhost" + rawTarget)
        let path = components?.path ?? rawTarget
        var query: [String: String] = [:]
        for item in components?.queryItems ?? [] {
            query[item.name] = item.value ?? ""
        }

        let request = CompanionHTTPRequest(
            method: method,
            path: path,
            query: query,
            headers: headers,
            body: body,
            remoteIP: remoteIP
        )
        return (request, trailing)
    }
}
