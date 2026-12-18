import Darwin
import DingPinCore
import Foundation

/// Lightweight local POSIX Unix domain socket server receiving NDJSON payloads from `tally-hook`.
final class AgentHookServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.tally.agenthook.server", qos: .utility)
    private let stateLock = NSLock()
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var activeSocketPath: String = ""
    private var payloadHandler: (@Sendable (AgentHookRawPayload) -> Void)?

    static func defaultSocketPath() -> String {
        if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let candidate = appSupport
                .appendingPathComponent("Tally", isDirectory: true)
                .appendingPathComponent("agent-hook.sock", isDirectory: false)
                .path
            if candidate.utf8.count < 100 {
                return candidate
            }
        }
        return "/tmp/tally-hook-\(getuid()).sock"
    }

    func start(
        socketPath: String = AgentHookServer.defaultSocketPath(),
        onPayload: @escaping @Sendable (AgentHookRawPayload) -> Void
    ) {
        queue.async { [self] in
            self.stopOnQueue()

            let fm = FileManager.default
            let dirURL = URL(fileURLWithPath: socketPath).deletingLastPathComponent()
            try? fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
            _ = Darwin.unlink(socketPath)

            let pathBytes = Array(socketPath.utf8CString)
            var addr = sockaddr_un()
            let maxSunPath = MemoryLayout.size(ofValue: addr.sun_path)
            guard pathBytes.count <= maxSunPath else { return }

            let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { return }

            var noSigPipe: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

            addr.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &addr.sun_path) { rawBuf in
                pathBytes.withUnsafeBytes { src in
                    rawBuf.copyMemory(from: src)
                }
            }

            let addrLen = socklen_t(MemoryLayout<sa_family_t>.size + pathBytes.count)
            let bound = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.bind(fd, sockPtr, addrLen)
                }
            }
            guard bound == 0 else {
                Darwin.close(fd)
                return
            }

            _ = Darwin.chmod(socketPath, 0o600)
            guard Darwin.listen(fd, 16) == 0 else {
                Darwin.close(fd)
                _ = Darwin.unlink(socketPath)
                return
            }

            let flags = fcntl(fd, F_GETFL, 0)
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in
                self?.acceptPendingConnections()
            }
            source.setCancelHandler {
                if fd >= 0 {
                    Darwin.close(fd)
                }
            }

            stateLock.withLock {
                self.listenFD = fd
                self.acceptSource = source
                self.activeSocketPath = socketPath
                self.payloadHandler = onPayload
            }
            source.resume()
        }
    }

    func stop() {
        queue.sync {
            stopOnQueue()
        }
    }

    private func stopOnQueue() {
        let (source, fd, path) = stateLock.withLock { () -> (DispatchSourceRead?, Int32, String) in
            let s = self.acceptSource
            let f = self.listenFD
            let p = self.activeSocketPath
            self.acceptSource = nil
            self.listenFD = -1
            self.activeSocketPath = ""
            self.payloadHandler = nil
            return (s, f, p)
        }
        if let source {
            source.cancel()
        } else if fd >= 0 {
            Darwin.close(fd)
        }
        if !path.isEmpty {
            _ = Darwin.unlink(path)
        }
    }

    private func acceptPendingConnections() {
        let fd = stateLock.withLock { listenFD }
        guard fd >= 0 else { return }

        while true {
            var clientAddr = sockaddr_un()
            var len = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.accept(fd, sockPtr, &len)
                }
            }
            if clientFD < 0 {
                break
            }
            readAndDispatch(clientFD: clientFD)
        }
    }

    private func readAndDispatch(clientFD: Int32) {
        defer { Darwin.close(clientFD) }
        // Accepted sockets on Darwin inherit O_NONBLOCK. Allow the helper time to send its first bytes.
        let flags = fcntl(clientFD, F_GETFL, 0)
        guard flags >= 0, fcntl(clientFD, F_SETFL, flags & ~O_NONBLOCK) == 0 else { return }
        var noSigPipe: Int32 = 1
        _ = setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 0, tv_usec: 150_000)
        guard setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size)) == 0 else { return }

        // A 64 KiB stdin payload is escaped again in the NDJSON envelope.
        let maxBytes = 6 * 65_536 + 4096
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while data.count < maxBytes {
            let chunk = Darwin.recv(clientFD, &buf, min(buf.count, maxBytes - data.count), 0)
            if chunk > 0 {
                data.append(contentsOf: buf[0..<chunk])
                if buf[0..<chunk].contains(0x0a) { break }
            } else {
                break
            }
        }
        guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
        let handler = stateLock.withLock { payloadHandler }
        guard let handler else { return }

        let decoder = JSONDecoder()
        for rawLine in text.split(separator: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let lineData = trimmed.data(using: .utf8),
                  let payload = try? decoder.decode(AgentHookRawPayload.self, from: lineData) else {
                continue
            }
            handler(payload)
        }
    }
}
