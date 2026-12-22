import Foundation
import Security

public struct CloudHTTPWireResult: Decodable, Sendable {
    public let status: Int
    public let body: String
    public let error: String

    public init(status: Int, body: String, error: String) {
        self.status = status
        self.body = body
        self.error = error
    }
}

public typealias CloudHTTPRequestHandler = @Sendable (
    _ method: String,
    _ url: String,
    _ headers: [String: String],
    _ body: String?,
    _ timeoutMs: Int
) async -> CloudHTTPWireResult

/// Pure-Swift HTTPS transport that loads public Tally Cloud configuration from
/// `cloud_endpoints.json` and verifies TLS certificates strictly against system roots,
/// adding optional bundled `custom-ca.pem` strictly for origins listed in `pinned_ca_origins`.
/// Used by standalone apps (such as `Tally Meeting`) without linking `libopenuu_core.a`.
public final class PinnedCACloudTransport: Sendable {
    public static let shared = PinnedCACloudTransport()

    private struct BundledEndpoints: Decodable {
        let cloud_url: String?
        let cloud_entitlement_pubkey: String?
        let pinned_ca_origins: [String]?
    }

    private final class TrustDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate, @unchecked Sendable {
        let anchorCertificates: [SecCertificate]
        let pinnedOrigins: Set<String>

        init(anchorCertificates: [SecCertificate], pinnedOrigins: Set<String>) {
            self.anchorCertificates = anchorCertificates
            self.pinnedOrigins = pinnedOrigins
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }

        func urlSession(
            _ session: URLSession,
            didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
                  let trust = challenge.protectionSpace.serverTrust else {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            let space = challenge.protectionSpace
            let origin = PinnedCACloudTransport.normalizeOrigin(
                scheme: space.protocol ?? "",
                host: space.host,
                port: space.port
            )
            // Strictly scope custom CA anchors to explicitly configured pinned_ca_origins.
            guard !anchorCertificates.isEmpty, let origin, pinnedOrigins.contains(origin) else {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            SecTrustSetAnchorCertificates(trust, anchorCertificates as CFArray)
            SecTrustSetAnchorCertificatesOnly(trust, false)
            var cfError: CFError?
            if SecTrustEvaluateWithError(trust, &cfError) {
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else {
                completionHandler(.cancelAuthenticationChallenge, nil)
            }
        }
    }

    private let trustDelegate: TrustDelegate
    private let session: URLSession

    public init() {
        let endpoints = Self.loadBundledEndpoints()
        let anchors = Self.loadAnchorCertificates()
        var pinned = Set<String>()
        if let envPinned = ProcessInfo.processInfo.environment["TALLY_PINNED_CA_ORIGINS"],
           !envPinned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            for item in envPinned.split(whereSeparator: { $0 == "," || $0 == ";" || $0.isWhitespace }) {
                if let norm = Self.normalizeOrigin(raw: String(item)) {
                    pinned.insert(norm)
                }
            }
        } else {
            for item in endpoints?.pinned_ca_origins ?? [] {
                if let norm = Self.normalizeOrigin(raw: item) {
                    pinned.insert(norm)
                }
            }
        }
        if !anchors.isEmpty && pinned.isEmpty {
            let envCloud = ProcessInfo.processInfo.environment["TALLY_CLOUD_URL"] ?? ""
            let fallbackCloud = envCloud.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? (endpoints?.cloud_url ?? "")
                : envCloud
            if let norm = Self.normalizeOrigin(raw: fallbackCloud) {
                pinned.insert(norm)
            }
        }
        let delegate = TrustDelegate(anchorCertificates: anchors, pinnedOrigins: pinned)
        self.trustDelegate = delegate
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 30
        cfg.connectionProxyDictionary = [:]
        self.session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
    }

    public func loadCloudConfig() -> CloudConfig {
        let env = ProcessInfo.processInfo.environment
        let envURL = (env["TALLY_CLOUD_URL"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let envPub = (env["TALLY_CLOUD_ENTITLEMENT_PUBKEY"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !envURL.isEmpty {
            return CloudConfig(cloudURL: envURL, entitlementPubkeyB64: envPub)
        }
        if let endpoints = Self.loadBundledEndpoints() {
            let cfg = CloudConfig(
                cloudURL: endpoints.cloud_url ?? "",
                entitlementPubkeyB64: endpoints.cloud_entitlement_pubkey ?? ""
            )
            if cfg.isEnabled {
                return cfg
            }
        }
        return CloudConfig()
    }

    public func request(
        method: String,
        url: String,
        headers: [String: String] = [:],
        body: String? = nil,
        timeoutMs: Int = 15_000
    ) async -> CloudHTTPWireResult {
        guard let parsedURL = URL(string: url) else {
            return CloudHTTPWireResult(status: 0, body: "", error: "invalid_url")
        }
        var req = URLRequest(url: parsedURL)
        req.httpMethod = method
        req.timeoutInterval = max(3.0, Double(timeoutMs) / 1000.0)
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        if let body {
            req.httpBody = Data(body.utf8)
        }
        do {
            let (data, response) = try await session.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let text = String(data: data, encoding: .utf8) ?? ""
            return CloudHTTPWireResult(status: status, body: text, error: "")
        } catch {
            return CloudHTTPWireResult(status: 0, body: "", error: error.localizedDescription)
        }
    }

    private static func loadBundledEndpoints() -> BundledEndpoints? {
        for name in ["cloud_endpoints", "default_endpoints"] {
            if let url = locateResource(named: name, ext: "json"),
               let data = try? Data(contentsOf: url),
               let parsed = try? JSONDecoder().decode(BundledEndpoints.self, from: data) {
                return parsed
            }
        }
        return nil
    }

    private static func normalizeOrigin(raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let comps = URLComponents(string: trimmed),
              let scheme = comps.scheme?.lowercased(), scheme == "https",
              let host = comps.host?.lowercased(), !host.isEmpty else {
            return nil
        }
        let port = comps.port ?? 443
        return normalizeOrigin(scheme: scheme, host: host, port: port)
    }

    private static func normalizeOrigin(scheme: String, host: String, port: Int) -> String? {
        let s = scheme.lowercased()
        let h = host.lowercased()
        guard s == "https", !h.isEmpty else { return nil }
        let formattedHost = h.contains(":") && !h.hasPrefix("[") ? "[\(h)]" : h
        if port <= 0 || port == 443 {
            return "https://\(formattedHost)"
        }
        return "https://\(formattedHost):\(port)"
    }

    private static func loadAnchorCertificates() -> [SecCertificate] {
        var pemTexts: [String] = []
        if let envCA = ProcessInfo.processInfo.environment["TALLY_CUSTOM_CA_PEM"] {
            let trimmed = envCA.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                // File-path-first resolution; fall back to inline PEM only if it contains a PEM header.
                let fm = FileManager.default
                if fm.fileExists(atPath: trimmed),
                   let fileText = try? String(contentsOfFile: trimmed, encoding: .utf8) {
                    pemTexts.append(fileText)
                } else if trimmed.contains("-----BEGIN CERTIFICATE-----") {
                    pemTexts.append(trimmed)
                }
            }
        }
        if let crtURL = locateResource(named: "custom-ca", ext: "pem"),
           let pem = try? String(contentsOf: crtURL, encoding: .utf8) {
            pemTexts.append(pem)
        }
        var certs: [SecCertificate] = []
        for pem in pemTexts {
            certs.append(contentsOf: parsePEMCertificates(pem))
        }
        return certs
    }

    private static func parsePEMCertificates(_ pem: String) -> [SecCertificate] {
        let begin = "-----BEGIN CERTIFICATE-----"
        let end = "-----END CERTIFICATE-----"
        var certs: [SecCertificate] = []
        var remainder = pem[...]
        while let startRange = remainder.range(of: begin),
              let endRange = remainder[startRange.upperBound...].range(of: end) {
            let b64 = remainder[startRange.upperBound..<endRange.lowerBound]
                .filter { !$0.isWhitespace }
            if let der = Data(base64Encoded: String(b64)),
               let cert = SecCertificateCreateWithData(nil, der as CFData) {
                certs.append(cert)
            }
            remainder = remainder[endRange.upperBound...]
        }
        return certs
    }

    private static func locateResource(named name: String, ext: String) -> URL? {
        if let bundled = Bundle.main.url(forResource: name, withExtension: ext) {
            return bundled
        }
        let fm = FileManager.default
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        let candidates = [
            cwd.appendingPathComponent("shared/network/\(name).\(ext)"),
            cwd.deletingLastPathComponent().appendingPathComponent("shared/network/\(name).\(ext)"),
            cwd.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("shared/network/\(name).\(ext)"),
        ]
        return candidates.first { fm.fileExists(atPath: $0.path) }
    }
}
