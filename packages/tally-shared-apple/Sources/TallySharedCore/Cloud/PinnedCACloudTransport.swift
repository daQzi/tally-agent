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

/// Pure-Swift HTTPS transport that loads public Tally Cloud defaults and verifies
/// TLS certificates strictly against system roots plus the public bundled `tally-origin.crt` CA.
/// Used by standalone apps (such as `Tally Meeting`) without linking `libopenuu_core.a`.
public final class PinnedCACloudTransport: Sendable {
    public static let shared = PinnedCACloudTransport()

    private final class TrustDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate, @unchecked Sendable {
        let anchorCertificates: [SecCertificate]

        init(anchorCertificates: [SecCertificate]) {
            self.anchorCertificates = anchorCertificates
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
            if !anchorCertificates.isEmpty {
                SecTrustSetAnchorCertificates(trust, anchorCertificates as CFArray)
                SecTrustSetAnchorCertificatesOnly(trust, false)
            }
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
        let anchors = Self.loadAnchorCertificates()
        let delegate = TrustDelegate(anchorCertificates: anchors)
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
        if let url = Self.locateResource(named: "default_endpoints", ext: "json"),
           let data = try? Data(contentsOf: url),
           let parsed = try? JSONDecoder().decode(CloudConfig.self, from: data),
           parsed.isEnabled {
            return parsed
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

    private static func loadAnchorCertificates() -> [SecCertificate] {
        var pemTexts: [String] = []
        if let envPEM = ProcessInfo.processInfo.environment["TALLY_CUSTOM_CA_PEM"],
           !envPEM.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            pemTexts.append(envPEM)
        }
        if let crtURL = locateResource(named: "tally-origin", ext: "crt"),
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
