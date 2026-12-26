import DingPinCore
import Foundation
import Testing

@Suite("Privileged Unlock Protocol, Secure Text Focus, Wake-on-LAN & AI Diagnostics")
struct PrivilegedUnlockAndEnhancementsTests {
    @Test("PrivilegedUnlockProtocol encodes/decodes request & response lines and rejects oversized frames")
    func unlockProtocolFraming() {
        let req = PrivilegedUnlockProtocol.Request(action: .unlock, password: "S3cr3t!Pass")
        let encoded = PrivilegedUnlockProtocol.encodeRequestLine(req)
        #expect(encoded != nil)
        #expect(encoded?.last == 0x0A)
        #expect(PrivilegedUnlockProtocol.decodeRequestLine(encoded!) == req)

        let res = PrivilegedUnlockProtocol.Response(ok: true, reason: "injected", version: "0.1.1")
        let resEncoded = PrivilegedUnlockProtocol.encodeResponseLine(res)
        #expect(resEncoded != nil)
        #expect(PrivilegedUnlockProtocol.decodeResponseLine(resEncoded!) == res)

        #expect(PrivilegedUnlockProtocol.decodeRequestLine(Data()) == nil)
        let oversized = Data(repeating: 0x41, count: PrivilegedUnlockProtocol.maxRequestBytes + 1)
        #expect(PrivilegedUnlockProtocol.decodeRequestLine(oversized) == nil)
    }

    @Test("PrivilegedUnlockProtocol authorizes only root or active graphical console user")
    func unlockPeerAuthorization() {
        #expect(PrivilegedUnlockProtocol.isAuthorizedPeerUID(0, consoleUID: 501, consoleUserName: nil))
        #expect(PrivilegedUnlockProtocol.isAuthorizedPeerUID(501, consoleUID: 501, consoleUserName: "alice"))
        #expect(!PrivilegedUnlockProtocol.isAuthorizedPeerUID(502, consoleUID: 501, consoleUserName: "alice"))
        #expect(!PrivilegedUnlockProtocol.isAuthorizedPeerUID(501, consoleUID: 501, consoleUserName: "loginwindow"))
        #expect(!PrivilegedUnlockProtocol.isAuthorizedPeerUID(501, consoleUID: 501, consoleUserName: ""))
        #expect(!PrivilegedUnlockProtocol.isAuthorizedPeerUID(501, consoleUID: 501, consoleUserName: nil))
    }

    @Test("PrivilegedUnlockProtocol respawns only when binary changed AND replacement signature is valid")
    func unlockBinaryReplacement() {
        let initial = PrivilegedUnlockProtocol.BinaryIdentity(device: 1, inode: 100, bundleVersion: "0.1.1")
        let upgraded = PrivilegedUnlockProtocol.BinaryIdentity(device: 1, inode: 200, bundleVersion: "0.1.2")

        #expect(!PrivilegedUnlockProtocol.shouldRespawnForReplacement(
            startup: initial,
            current: initial,
            signatureValid: { true }
        ))
        #expect(!PrivilegedUnlockProtocol.shouldRespawnForReplacement(
            startup: initial,
            current: upgraded,
            signatureValid: { false }
        ))
        #expect(PrivilegedUnlockProtocol.shouldRespawnForReplacement(
            startup: initial,
            current: upgraded,
            signatureValid: { true }
        ))
        #expect(PrivilegedUnlockProtocol.isInstalledInApplications(bundlePath: "/Applications/Tally Agent.app"))
        #expect(!PrivilegedUnlockProtocol.isInstalledInApplications(bundlePath: "/Users/alice/Downloads/Tally Agent.app"))
    }

    @Test("RemoteTextInput recognizes AXSecureTextField role, subrole, and secure event input")
    func secureTextFieldDetection() {
        #expect(RemoteTextInput.isEditable(role: "AXSecureTextField", enabled: true, editable: true, valueSettable: true, supportsSelection: false))
        #expect(RemoteTextInput.isSecureField(role: "AXSecureTextField", subrole: nil))
        #expect(RemoteTextInput.isSecureField(role: "AXTextField", subrole: "AXSecureTextField"))
        #expect(RemoteTextInput.isSecureField(role: "AXTextField", subrole: nil, secureEventInputActive: true))
        #expect(!RemoteTextInput.isSecureField(role: "AXTextField", subrole: "AXSearchField", secureEventInputActive: false))
    }

    @Test("WakeOnLAN normalizes MACs, rejects invalid addresses, and builds exact 102-byte magic packets")
    func wakeOnLanPacketAndMacValidation() {
        #expect(WakeOnLAN.normalizeMACAddress("aa:bb:cc:dd:ee:ff") == "AA:BB:CC:DD:EE:FF")
        #expect(WakeOnLAN.normalizeMACAddress("01-23-45-67-89-ab") == "01:23:45:67:89:AB")
        #expect(WakeOnLAN.normalizeMACAddress("0123456789ab") == "01:23:45:67:89:AB")
        #expect(WakeOnLAN.normalizeMACAddress("00:00:00:00:00:00") == nil)
        #expect(WakeOnLAN.normalizeMACAddress("FF:FF:FF:FF:FF:FF") == nil)
        #expect(WakeOnLAN.normalizeMACAddress("not-a-mac") == nil)

        let packet = WakeOnLAN.buildMagicPacket(macAddress: "12:34:56:78:9A:BC")
        #expect(packet?.count == 102)
        if let bytes = packet {
            #expect(Array(bytes[0..<6]) == [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])
            for i in 0..<16 {
                let start = 6 + i * 6
                #expect(Array(bytes[start..<(start + 6)]) == [0x12, 0x34, 0x56, 0x78, 0x9A, 0xBC])
            }
        }
        #expect(WakeOnLAN.directedBroadcastIPv4(for: "192.168.50.14:39481") == "192.168.50.255")
        #expect(WakeOnLAN.directedBroadcastIPv4(for: "invalid") == nil)
    }

    @Test("DiagnosticPromptBuilder strips tokens, Bearer headers, passwords, and PINs before copying")
    func diagnosticPromptRedaction() {
        let snapshot = DiagnosticPromptBuilder.Snapshot(
            platform: "macOS 15.4 (arm64)",
            appVersion: "Tally Agent 0.1.1 (20002)",
            scenario: "锁屏解锁排查",
            error: "HTTP 401 Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.secret relay_token=abc123 pin=987654 password=MyRealPassword",
            statusLines: ["screen=true, access_token=topsecret999"]
        )
        let prompt = DiagnosticPromptBuilder.buildPrompt(snapshot, chinese: true)
        #expect(prompt.contains("macOS 15.4 (arm64)"))
        #expect(prompt.contains("<redacted>"))
        for leaked in ["eyJhbGciOiJIUzI1NiJ9", "abc123", "987654", "MyRealPassword", "topsecret999"] {
            #expect(!prompt.contains(leaked))
        }
    }
}
