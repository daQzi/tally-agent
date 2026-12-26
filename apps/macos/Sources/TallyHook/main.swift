import Darwin
import Foundation

// Fast (<5ms), non-blocking native hook forwarder for Tally.
// Never blocks or fails the calling CLI agent (always exits 0).

private struct RawPayload: Encodable {
    let agent: String
    let event: String
    let rawJSON: String?
    let title: String?
    let message: String?
    let phase: String?
    let cwd: String?
    let pid: Int32
    let ancestorPIDs: [Int32]
    let envContext: [String: String]?
    let timestampMs: UInt64
}

private func collectEnvContext() -> [String: String]? {
    let env = ProcessInfo.processInfo.environment
    let keys = [
        "TERM_PROGRAM",
        "TMUX",
        "TMUX_PANE",
        "ITERM_SESSION_ID",
        "WEZTERM_PANE",
        "KITTY_WINDOW_ID",
        "KITTY_LISTEN_ON",
        "VSCODE_IPC_HOOK_CLI",
        "VSCODE_PID",
    ]
    var ctx: [String: String] = [:]
    for key in keys {
        if let value = env[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
            ctx[key] = String(value.prefix(256))
        }
    }
    for fd in [STDERR_FILENO, STDOUT_FILENO, STDIN_FILENO] {
        if isatty(fd) != 0, let raw = ttyname(fd) {
            let tty = String(cString: raw).trimmingCharacters(in: .whitespacesAndNewlines)
            if !tty.isEmpty {
                ctx["TTY"] = tty
                break
            }
        }
    }
    return ctx.isEmpty ? nil : ctx
}

private func collectAncestorPIDs(limit: Int = 16) -> [Int32] {
    var result: [Int32] = []
    var current = getppid()
    var seen = Set<Int32>([getpid()])
    while current > 1, result.count < limit, !seen.contains(current) {
        seen.insert(current)
        result.append(current)
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, current]
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0,
              size == MemoryLayout<kinfo_proc>.stride else {
            break
        }
        let next = info.kp_eproc.e_ppid
        if next <= 1 || next == current { break }
        current = next
    }
    return result
}

private func readStdinBounded(maxBytes: Int = 65_536) -> String? {
    guard isatty(STDIN_FILENO) == 0 else { return nil }
    var pfd = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
    guard poll(&pfd, 1, 50) > 0 else { return nil }

    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while data.count < maxBytes {
        let remaining = min(buffer.count, maxBytes - data.count)
        let n = Darwin.read(STDIN_FILENO, &buffer, remaining)
        if n > 0 {
            data.append(contentsOf: buffer[0..<n])
            if n < remaining {
                var nextPoll = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
                if poll(&nextPoll, 1, 5) <= 0 { break }
            }
        } else {
            break
        }
    }
    guard !data.isEmpty,
          let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
          !text.isEmpty else {
        return nil
    }
    return text
}

private func defaultSocketPath() -> String {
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

private func sendNDJSONLine(_ line: Data, socketPath: String) {
    let pathBytes = Array(socketPath.utf8CString)
    var addr = sockaddr_un()
    let maxSunPath = MemoryLayout.size(ofValue: addr.sun_path)
    guard pathBytes.count <= maxSunPath else { return }

    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return }
    defer { Darwin.close(fd) }

    var noSigPipe: Int32 = 1
    _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

    let flags = fcntl(fd, F_GETFL, 0)
    _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

    addr.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &addr.sun_path) { rawBuf in
        pathBytes.withUnsafeBytes { src in
            rawBuf.copyMemory(from: src)
        }
    }

    let addrLen = socklen_t(MemoryLayout<sa_family_t>.size + pathBytes.count)
    let connectRes = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
            Darwin.connect(fd, sockPtr, addrLen)
        }
    }

    if connectRes != 0 {
        guard errno == EINPROGRESS else { return }
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&pfd, 1, 250) > 0, (pfd.revents & Int16(POLLOUT)) != 0 else { return }
        var sockErr: Int32 = 0
        var errLen = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &sockErr, &errLen) == 0, sockErr == 0 else { return }
    }

    _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK)
    var tv = timeval(tv_sec: 0, tv_usec: 250_000)
    _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

    var packet = line
    packet.append(0x0a)
    packet.withUnsafeBytes { rawPtr in
        guard let base = rawPtr.baseAddress else { return }
        var sent = 0
        while sent < packet.count {
            let written = Darwin.send(fd, base.advanced(by: sent), packet.count - sent, 0)
            if written <= 0 { break }
            sent += written
        }
    }
}

private func run() {
    let args = Array(CommandLine.arguments.dropFirst())
    var agent = "custom"
    var event = ""
    var phase: String?
    var title: String?
    var message: String?
    var cwd: String?
    var socketPath = ProcessInfo.processInfo.environment["TALLY_HOOK_SOCKET"] ?? defaultSocketPath()
    var emitStdoutJSON = false
    var positionalJSON: String?

    var i = 0
    while i < args.count {
        let arg = args[i]
        switch arg {
        case "emit":
            if event.isEmpty { event = "emit" }
        case "--agent":
            if i + 1 < args.count { agent = args[i + 1]; i += 1 }
        case "--event":
            if i + 1 < args.count { event = args[i + 1]; i += 1 }
        case "--phase":
            if i + 1 < args.count { phase = args[i + 1]; i += 1 }
        case "--title":
            if i + 1 < args.count { title = args[i + 1]; i += 1 }
        case "--message":
            if i + 1 < args.count { message = args[i + 1]; i += 1 }
        case "--cwd":
            if i + 1 < args.count { cwd = args[i + 1]; i += 1 }
        case "--socket":
            if i + 1 < args.count { socketPath = args[i + 1]; i += 1 }
        case "--json-stdout":
            emitStdoutJSON = true
        default:
            let trimmed = arg.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("{") && trimmed.hasSuffix("}") {
                positionalJSON = trimmed
            }
        }
        i += 1
    }

    let rawJSON = readStdinBounded() ?? positionalJSON
    let resolvedCwd = cwd ?? FileManager.default.currentDirectoryPath
    let ancestors = collectAncestorPIDs()
    let envContext = collectEnvContext()
    let payload = RawPayload(
        agent: agent,
        event: event,
        rawJSON: rawJSON,
        title: title,
        message: message,
        phase: phase,
        cwd: resolvedCwd,
        pid: Int32(getpid()),
        ancestorPIDs: ancestors,
        envContext: envContext,
        timestampMs: UInt64(Date().timeIntervalSince1970 * 1000)
    )

    if let data = try? JSONEncoder().encode(payload) {
        sendNDJSONLine(data, socketPath: socketPath)
    }

    if emitStdoutJSON {
        print("{}")
        fflush(stdout)
    }
}

run()
exit(0)
