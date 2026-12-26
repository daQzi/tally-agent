import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Darwin
import DingPinCore
import Foundation
import IOKit.pwr_mgt
@preconcurrency import Security
import ServiceManagement
import SystemConfiguration

public enum PrivilegedUnlockDaemonStatus: String, Equatable, Sendable {
    case enabled
    case requiresApproval
    case notInApplications
    case disabled

    public var isRegistered: Bool {
        self == .enabled || self == .requiresApproval
    }
}

/// Manages Tally Agent's embedded `SMAppService.daemon` helper (`Contents/MacOS/Tally --unlock-daemon`)
/// and communicates with it over an authenticated root-owned local Unix socket so remote lock-screen
/// unlock works reliably across macOS lock-screen session isolation.
public final class PrivilegedUnlockService: @unchecked Sendable {
    public static let shared = PrivilegedUnlockService()

    private let bundleURL: URL
    private let socketPath: String

    public init(
        bundleURL: URL = Bundle.main.bundleURL,
        socketPath: String = PrivilegedUnlockProtocol.socketPath
    ) {
        self.bundleURL = bundleURL
        self.socketPath = socketPath
    }

    public var isInstalledInApplications: Bool {
        PrivilegedUnlockProtocol.isInstalledInApplications(bundlePath: bundleURL.path)
    }

    public var service: SMAppService {
        SMAppService.daemon(plistName: PrivilegedUnlockProtocol.plistName)
    }

    public var status: PrivilegedUnlockDaemonStatus {
        guard bundleURL.pathExtension == "app" else { return .disabled }
        switch service.status {
        case .enabled:
            return .enabled
        case .requiresApproval:
            return .requiresApproval
        case .notRegistered, .notFound:
            return isInstalledInApplications ? .disabled : .notInApplications
        @unknown default:
            return .disabled
        }
    }

    public var isSocketReachable: Bool {
        sendRequest(.init(action: .ping), timeoutSeconds: 0.6)?.ok == true
    }

    @discardableResult
    public func setEnabled(_ enabled: Bool) throws -> PrivilegedUnlockDaemonStatus {
        guard bundleURL.pathExtension == "app" else {
            throw NSError(
                domain: "app.tally.unlockdaemon",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "请先通过 Tally Agent.app 运行以注册后台解锁服务"]
            )
        }
        if enabled {
            if !isInstalledInApplications {
                throw NSError(
                    domain: "app.tally.unlockdaemon",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "请先将 Tally Agent.app 拖入「应用程序 (/Applications)」文件夹后再启用锁屏远程解锁服务"]
                )
            }
            do {
                try service.register()
            } catch {
                if service.status == .requiresApproval {
                    return .requiresApproval
                }
                throw error
            }
            return status
        } else {
            do {
                try service.unregister()
            } catch {
                if service.status == .notRegistered || service.status == .notFound {
                    return .disabled
                }
                throw error
            }
            return status
        }
    }

    public func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    public func sendUnlock(password: String) -> PrivilegedUnlockProtocol.Response? {
        sendRequest(.init(action: .unlock, password: password), timeoutSeconds: 8.0)
    }

    public func sendLock() -> PrivilegedUnlockProtocol.Response? {
        sendRequest(.init(action: .lock), timeoutSeconds: 2.0)
    }

    public func sendWake() -> PrivilegedUnlockProtocol.Response? {
        sendRequest(.init(action: .wake), timeoutSeconds: 2.0)
    }

    public func sendRequest(
        _ request: PrivilegedUnlockProtocol.Request,
        timeoutSeconds: TimeInterval
    ) -> PrivilegedUnlockProtocol.Response? {
        guard let payload = PrivilegedUnlockProtocol.encodeRequestLine(request) else { return nil }
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var nosig: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))

        var tv = timeval(
            tv_sec: Int(max(1, ceil(timeoutSeconds))),
            tv_usec: 0
        )
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path)
        let pathBytes = Array(socketPath.utf8)
        guard pathBytes.count < maxPathLen else { return nil }
        withUnsafeMutablePointer(to: &addr.sun_path.0) { ptr in
            pathBytes.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                memcpy(ptr, base, buf.count)
                ptr.advanced(by: buf.count).pointee = 0
            }
        }

        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { return nil }

        let wroteAll = payload.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if n <= 0 {
                    if errno == EINTR { continue }
                    return false
                }
                written += n
            }
            return true
        }
        guard wroteAll else { return nil }

        var reply = Data()
        var buf = [UInt8](repeating: 0, count: 1024)
        while reply.count < PrivilegedUnlockProtocol.maxRequestBytes {
            let n = Darwin.read(fd, &buf, buf.count)
            if n < 0 {
                if errno == EINTR { continue }
                break
            }
            if n == 0 { break }
            reply.append(buf, count: n)
            if let nl = reply.firstIndex(of: 0x0A) {
                return PrivilegedUnlockProtocol.decodeResponseLine(Data(reply.prefix(upTo: nl)))
            }
        }
        return PrivilegedUnlockProtocol.decodeResponseLine(reply)
    }
}

/// Headless root daemon entrypoint (`Tally --unlock-daemon`) registered via `SMAppService.daemon`.
/// Authenticates every local Unix socket peer via kernel `LOCAL_PEERTOKEN` + `SecCodeCheckValidity`
/// against this bundle's own Designated Requirement and active console user check.
enum PrivilegedUnlockDaemon {
    private final class ShutdownFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var triggered = false

        func triggerOnce() -> Bool {
            lock.withLock {
                if triggered { return false }
                triggered = true
                return true
            }
        }
    }

    private nonisolated(unsafe) static let designatedRequirement: SecRequirement? = {
        var selfCode: SecCode?
        guard SecCodeCopySelf([], &selfCode) == errSecSuccess, let selfCode else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(selfCode, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var req: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(staticCode, [], &req) == errSecSuccess else { return nil }
        return req
    }()

    static func run() -> Never {
        signal(SIGPIPE, SIG_IGN)
        let executablePath = Bundle.main.executablePath ?? CommandLine.arguments.first ?? ""
        let startupIdentity = captureBinaryIdentity(atPath: executablePath)
        _ = designatedRequirement

        let dir = PrivilegedUnlockProtocol.socketDirectory
        mkdir(dir, 0o755)
        chmod(dir, 0o755)

        let sockPath = PrivilegedUnlockProtocol.socketPath
        unlink(sockPath)

        let serverFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard serverFD >= 0 else {
            NSLog("Tally unlock daemon: socket() failed (%d)", errno)
            exit(1)
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        _ = withUnsafeMutablePointer(to: &addr.sun_path.0) { ptr in
            sockPath.withCString { cstr in
                strncpy(ptr, cstr, maxLen - 1)
            }
        }
        let bindRes = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(serverFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindRes == 0, Darwin.listen(serverFD, 8) == 0 else {
            NSLog("Tally unlock daemon: bind/listen failed (%d)", errno)
            Darwin.close(serverFD)
            exit(1)
        }
        chmod(sockPath, 0o666)
        NSLog("Tally unlock daemon: ready on %@", sockPath)

        let acceptQueue = DispatchQueue(label: "app.tally.unlockdaemon.accept", qos: .userInteractive)
        let monitorQueue = DispatchQueue(label: "app.tally.unlockdaemon.monitor", qos: .utility)
        let workerQueue = DispatchQueue(label: "app.tally.unlockdaemon.worker", qos: .userInteractive)
        let shutdownFlag = ShutdownFlag()

        let checkBinaryReplacement: @Sendable (Int32) -> Bool = { incomingFD in
            guard let startupIdentity else { return false }
            let current = captureBinaryIdentity(atPath: executablePath)
            let replaced = PrivilegedUnlockProtocol.shouldRespawnForReplacement(
                startup: startupIdentity,
                current: current,
                signatureValid: { verifyOnDiskCodeSignature(atPath: executablePath) }
            )
            guard replaced else { return false }
            if incomingFD >= 0 { Darwin.close(incomingFD) }
            if shutdownFlag.triggerOnce() {
                NSLog("Tally unlock daemon: bundle replaced on disk, exiting for launchd respawn")
                Darwin.close(serverFD)
                unlink(sockPath)
                exit(0)
            }
            return true
        }

        let timer = DispatchSource.makeTimerSource(queue: monitorQueue)
        timer.schedule(deadline: .now() + .seconds(5), repeating: .seconds(5), leeway: .seconds(1))
        timer.setEventHandler {
            _ = checkBinaryReplacement(-1)
        }
        timer.resume()

        let versionString = startupIdentity?.bundleVersion
        acceptQueue.async {
            while true {
                let clientFD = Darwin.accept(serverFD, nil, nil)
                if clientFD < 0 {
                    if errno == EBADF || errno == EINVAL { return }
                    continue
                }
                if checkBinaryReplacement(clientFD) {
                    return
                }
                guard authenticatePeer(clientFD) else {
                    Darwin.close(clientFD)
                    continue
                }
                workerQueue.async {
                    handleClientConnection(clientFD, version: versionString)
                }
            }
        }

        withExtendedLifetime(timer) {
            RunLoop.main.run()
        }
        exit(0)
    }

    private static func captureBinaryIdentity(atPath path: String) -> PrivilegedUnlockProtocol.BinaryIdentity? {
        guard !path.isEmpty else { return nil }
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        let plistURL = URL(fileURLWithPath: path)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Info.plist")
        let version: String?
        if let data = try? Data(contentsOf: plistURL),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            version = plist["CFBundleShortVersionString"] as? String
        } else {
            version = nil
        }
        return PrivilegedUnlockProtocol.BinaryIdentity(
            device: UInt64(st.st_dev),
            inode: UInt64(st.st_ino),
            bundleVersion: version
        )
    }

    private static func verifyOnDiskCodeSignature(atPath path: String) -> Bool {
        guard let requirement = designatedRequirement else { return false }
        var staticCode: SecStaticCode?
        let url = URL(fileURLWithPath: path) as CFURL
        guard SecStaticCodeCreateWithPath(url, [], &staticCode) == errSecSuccess,
              let staticCode else {
            return false
        }
        return SecStaticCodeCheckValidity(staticCode, [], requirement) == errSecSuccess
    }

    private static func authenticatePeer(_ fd: Int32) -> Bool {
        guard let requirement = designatedRequirement else { return false }
        var token = audit_token_t()
        var tokenLen = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &tokenLen) == 0,
              tokenLen == socklen_t(MemoryLayout<audit_token_t>.size) else {
            return false
        }

        var peerUID: uid_t = 0
        var peerGID: gid_t = 0
        guard getpeereid(fd, &peerUID, &peerGID) == 0,
              peerUID == uid_t(token.val.1) else {
            return false
        }

        var consoleUID: uid_t = 0
        let consoleUser = SCDynamicStoreCopyConsoleUser(nil, &consoleUID, nil) as String?
        guard PrivilegedUnlockProtocol.isAuthorizedPeerUID(
            UInt32(peerUID),
            consoleUID: UInt32(consoleUID),
            consoleUserName: consoleUser
        ) else {
            return false
        }

        let tokenData = withUnsafeBytes(of: &token) { Data($0) }
        let attrs = [kSecGuestAttributeAudit: tokenData] as CFDictionary
        var peerCode: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attrs, [], &peerCode) == errSecSuccess,
              let peerCode else {
            return false
        }
        return SecCodeCheckValidity(peerCode, [], requirement) == errSecSuccess
    }

    private static func handleClientConnection(_ fd: Int32, version: String?) {
        defer { Darwin.close(fd) }
        var tv = timeval(tv_sec: 4, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 1024)
        var requestLine: Data?

        while buffer.count < PrivilegedUnlockProtocol.maxRequestBytes {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n < 0 {
                if errno == EINTR { continue }
                break
            }
            if n == 0 { break }
            buffer.append(chunk, count: n)
            if let nl = buffer.firstIndex(of: 0x0A) {
                requestLine = Data(buffer.prefix(upTo: nl))
                break
            }
        }

        guard let line = requestLine,
              let request = PrivilegedUnlockProtocol.decodeRequestLine(line) else {
            writeResponse(fd, .init(ok: false, reason: "invalid_request", version: version))
            return
        }

        switch request.action {
        case .ping:
            writeResponse(fd, .init(ok: true, reason: "pong", version: version))
        case .wake:
            declareDisplayWakeActivity()
            writeResponse(fd, .init(ok: true, reason: "woke", version: version))
        case .lock:
            let posted = MacScreenUnlocker.postLockScreenShortcut()
            writeResponse(fd, .init(ok: posted, reason: posted ? "locked" : "lock_failed", version: version))
        case .unlock:
            guard let pwd = request.password, !pwd.isEmpty else {
                writeResponse(fd, .init(ok: false, reason: "empty_password", version: version))
                return
            }
            declareDisplayWakeActivity()
            usleep(450_000)
            MacScreenUnlocker.typePasswordIntoLockScreen(pwd)
            writeResponse(fd, .init(ok: true, reason: "injected", version: version))
        }
    }

    private static func declareDisplayWakeActivity() {
        var assertionID: IOPMAssertionID = 0
        if IOPMAssertionDeclareUserActivity(
            "Tally Remote Unlock" as CFString,
            kIOPMUserActiveLocal,
            &assertionID
        ) == kIOReturnSuccess, assertionID != 0 {
            let capturedID = assertionID
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.0) {
                IOPMAssertionRelease(capturedID)
            }
        }
    }

    private static func writeResponse(_ fd: Int32, _ response: PrivilegedUnlockProtocol.Response) {
        guard let data = PrivilegedUnlockProtocol.encodeResponseLine(response) else { return }
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                if n <= 0 {
                    if errno == EINTR { continue }
                    break
                }
                offset += n
            }
        }
    }
}
