import CryptoKit
import DingPinCore
import Foundation
import Network
import Security

/// Manages a persistent local ECDSA P-256 TLS 1.3 identity imported in-memory (`kSecImportToMemoryOnly`)
/// so ad-hoc builds never trigger macOS login keychain authorization prompts.
public struct RemoteTLSIdentity: @unchecked Sendable {
    public let identity: SecIdentity
    public let certificate: SecCertificate
    public let certificateDER: Data
    public let fingerprintSHA256Hex: String

    public func makeTLSOptions() -> NWProtocolTLS.Options {
        let options = NWProtocolTLS.Options()
        let secOpts = options.securityProtocolOptions
        if let secIdentity = sec_identity_create(identity) {
            sec_protocol_options_set_local_identity(secOpts, secIdentity)
        }
        sec_protocol_options_set_min_tls_protocol_version(secOpts, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(secOpts, .TLSv13)
        return options
    }

    public static func defaultStorageDirectoryURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("Tally", isDirectory: true)
            .appendingPathComponent("remote-tls", isDirectory: true)
    }

    public static func loadOrCreate(directoryURL: URL? = nil) throws -> RemoteTLSIdentity {
        let dir = directoryURL ?? defaultStorageDirectoryURL()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        let p12URL = dir.appendingPathComponent("identity.p12")
        let passURL = dir.appendingPathComponent("passphrase.txt")
        let certURL = dir.appendingPathComponent("cert.pem")
        let keyURL = dir.appendingPathComponent("key.pem")

        if FileManager.default.fileExists(atPath: p12URL.path),
           FileManager.default.fileExists(atPath: passURL.path),
           let loaded = try? importPKCS12InMemory(p12URL: p12URL, passphraseURL: passURL) {
            return loaded
        }

        // Generate fresh ECDSA P-256 identity via macOS built-in openssl (LibreSSL)
        try? FileManager.default.removeItem(at: p12URL)
        try? FileManager.default.removeItem(at: passURL)
        try? FileManager.default.removeItem(at: certURL)
        try? FileManager.default.removeItem(at: keyURL)

        let passphrase = CompanionSecurityToken.generateHexToken(byteCount: 16)
        try Data(passphrase.utf8).write(to: passURL, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: passURL.path)

        try runOpenSSL(["ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", keyURL.path])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyURL.path)

        try runOpenSSL([
            "req", "-new", "-x509",
            "-key", keyURL.path,
            "-out", certURL.path,
            "-days", "3650",
            "-sha256",
            "-subj", "/CN=DingPin Remote Host"
        ])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: certURL.path)

        try runOpenSSL([
            "pkcs12", "-export",
            "-inkey", keyURL.path,
            "-in", certURL.path,
            "-out", p12URL.path,
            "-name", "DingPinRemoteHost",
            "-passout", "file:\(passURL.path)"
        ])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: p12URL.path)

        return try importPKCS12InMemory(p12URL: p12URL, passphraseURL: passURL)
    }

    private static func importPKCS12InMemory(p12URL: URL, passphraseURL: URL) throws -> RemoteTLSIdentity {
        let p12Data = try Data(contentsOf: p12URL)
        let rawPass = try String(contentsOf: passphraseURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let options: [String: Any] = [
            kSecImportExportPassphrase as String: rawPass,
            kSecImportToMemoryOnly as String: kCFBooleanTrue as Any
        ]

        var rawItems: CFArray?
        let status = SecPKCS12Import(p12Data as CFData, options as CFDictionary, &rawItems)
        guard status == errSecSuccess,
              let items = rawItems as? [[String: Any]]
        else {
            throw NSError(
                domain: "app.tally.remote.tls",
                code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: "导入本地 TLS 证书失败 (OSStatus=\(status))"]
            )
        }

        for entry in items {
            guard let rawIdentity = entry[kSecImportItemIdentity as String] else { continue }
            let secIdentity = unsafeDowncast(rawIdentity as AnyObject, to: SecIdentity.self)
            var certOut: SecCertificate?
            guard SecIdentityCopyCertificate(secIdentity, &certOut) == errSecSuccess,
                  let cert = certOut
            else {
                continue
            }
            let derData = SecCertificateCopyData(cert) as Data
            let fp = RemotePairURI.sha256Hex(of: derData)
            return RemoteTLSIdentity(
                identity: secIdentity,
                certificate: cert,
                certificateDER: derData,
                fingerprintSHA256Hex: fp
            )
        }

        throw NSError(
            domain: "app.tally.remote.tls",
            code: -1,
            userInfo: [NSLocalizedDescriptionKey: "PKCS12 证书缺少有效的 SecIdentity"]
        )
    }

    private static func runOpenSSL(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        process.arguments = arguments
        let stderrPipe = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = stderrPipe
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            let errMsg = String(data: errData, encoding: .utf8) ?? "openssl exited \(process.terminationStatus)"
            throw NSError(
                domain: "app.tally.remote.tls",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "生成本地 TLS 证书失败: \(errMsg)"]
            )
        }
    }
}
