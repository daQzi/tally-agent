import COpenUUCore
import DingPinCore
import Foundation
import Network

struct DiscoveredPeer: Codable, Identifiable, Hashable, Sendable {
    let device_id: String
    let device_name: String
    let os: String
    let addresses: [String]
    let port: UInt16
    let protocol_version: UInt32
    let device_code: String?
    let endpoint_id: String?

    var id: String { device_id }
    var preferredIP: String {
        addresses.first(where: { !$0.contains(":") }) ?? addresses.first ?? "127.0.0.1"
    }
}

struct ManagedNetworkEndpoints: Decodable, Sendable {
    let cloud_url: String
    let cloud_entitlement_pubkey: String
    let coord_url: String
    let relay_url: String
    let relay_configured: Bool
    let direct_domains: [String]
    let stun_hosts: [String]
    let releases_page_url: String
    let sparkle_feed_url: String
    let is_cloud_managed: Bool

    init(
        cloud_url: String = "",
        cloud_entitlement_pubkey: String = "",
        coord_url: String = "",
        relay_url: String = "",
        relay_configured: Bool = false,
        direct_domains: [String] = [],
        stun_hosts: [String] = [],
        releases_page_url: String = "https://github.com/daQzi/tally/releases/",
        sparkle_feed_url: String = "https://github.com/daQzi/tally/releases/latest/download/appcast.xml",
        is_cloud_managed: Bool = false
    ) {
        self.cloud_url = cloud_url
        self.cloud_entitlement_pubkey = cloud_entitlement_pubkey
        self.coord_url = coord_url
        self.relay_url = relay_url
        self.relay_configured = relay_configured
        self.direct_domains = direct_domains
        self.stun_hosts = stun_hosts
        self.releases_page_url = releases_page_url
        self.sparkle_feed_url = sparkle_feed_url
        self.is_cloud_managed = is_cloud_managed
    }

    static let current: Self = {
        guard let raw = openuu_get_managed_wan_config_json() else { return Self() }
        defer { openuu_free_string(raw) }
        return (try? JSONDecoder().decode(Self.self, from: Data(String(cString: raw).utf8))) ?? Self()
    }()
}

struct SelfHostedBootstrapResult: Decodable, Sendable {
    let ok: Bool
    let coord_url: String?
    let relay_urls: [String]?
    let direct_domains: [String]?
    let error: String?
}

enum ManagedCloudConfigLoader {
    static func current() -> CloudConfig {
        let env = ProcessInfo.processInfo.environment
        let envURL = (env["TALLY_CLOUD_URL"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let envPub = (env["TALLY_CLOUD_ENTITLEMENT_PUBKEY"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !envURL.isEmpty {
            return CloudConfig(cloudURL: envURL, entitlementPubkeyB64: envPub)
        }
        guard let raw = openuu_get_cloud_config_json() else { return CloudConfig() }
        defer { openuu_free_string(raw) }
        return (try? JSONDecoder().decode(CloudConfig.self, from: Data(String(cString: raw).utf8)))
            ?? CloudConfig()
    }

    static func verifyEd25519(pubkeyB64: String, payloadB64: String, signatureB64: String) -> Bool {
        pubkeyB64.withCString { pk in
            payloadB64.withCString { pl in
                signatureB64.withCString { sig in
                    openuu_verify_ed25519_b64(pk, pl, sig) == 1
                }
            }
        }
    }

    struct CloudHTTPWireResult: Decodable, Sendable {
        let status: Int
        let body: String
        let error: String
    }

    static func httpRequest(
        method: String,
        url: String,
        headers: [String: String] = [:],
        body: String? = nil,
        timeoutMs: Int = 15_000
    ) async -> CloudHTTPWireResult {
        struct WireReq: Encodable {
            let method: String
            let url: String
            let headers: [String: String]
            let body: String?
            let timeout_ms: Int
        }
        let req = WireReq(method: method, url: url, headers: headers, body: body, timeout_ms: timeoutMs)
        guard let encoded = try? JSONEncoder().encode(req),
              let reqStr = String(data: encoded, encoding: .utf8)
        else {
            return CloudHTTPWireResult(status: 0, body: "", error: "encode_failed")
        }
        return await Task.detached(priority: .userInitiated) {
            guard let rawPtr = reqStr.withCString({ openuu_cloud_http_request_json($0) }) else {
                return CloudHTTPWireResult(status: 0, body: "", error: "null_response")
            }
            defer { openuu_free_string(rawPtr) }
            let respStr = String(cString: rawPtr)
            if let data = respStr.data(using: .utf8),
               let parsed = try? JSONDecoder().decode(CloudHTTPWireResult.self, from: data) {
                return parsed
            }
            return CloudHTTPWireResult(status: 0, body: respStr, error: "decode_failed")
        }.value
    }
}

struct NetworkOperationsSettings: Codable, Equatable, Sendable {
    var coord_url: String
    var relay_url: String
    var relay_auth_token = ""

    static var defaults: Self {
        let endpoints = ManagedNetworkEndpoints.current
        return Self(coord_url: endpoints.coord_url, relay_url: endpoints.relay_url)
    }

    static func load() -> Self {
        guard let raw = openuu_get_network_override_json(nil) else { return defaults }
        defer { openuu_free_string(raw) }
        return (try? JSONDecoder().decode(Self.self, from: Data(String(cString: raw).utf8))) ?? defaults
    }

    func save() -> Int32 {
        guard let json = try? JSONEncoder().encode(self) else { return -4 }
        return String(decoding: json, as: UTF8.self).withCString {
            openuu_set_network_override_json(nil, $0)
        }
    }

    func checkConnectivity() async -> Int32 {
        await Task.detached(priority: .utility) {
            guard let json = try? JSONEncoder().encode(self) else { return Int32(-4) }
            return String(decoding: json, as: UTF8.self).withCString { openuu_check_network_endpoints($0) }
        }.value
    }

    static func fetchBootstrap(coordURL: String) async -> SelfHostedBootstrapResult {
        await Task.detached(priority: .userInitiated) {
            let trimmed = coordURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let raw = trimmed.withCString({ openuu_fetch_selfhosted_bootstrap_json($0) }) else {
                return SelfHostedBootstrapResult(ok: false, coord_url: nil, relay_urls: nil, direct_domains: nil, error: "null_response")
            }
            defer { openuu_free_string(raw) }
            return (try? JSONDecoder().decode(SelfHostedBootstrapResult.self, from: Data(String(cString: raw).utf8)))
                ?? SelfHostedBootstrapResult(ok: false, coord_url: nil, relay_urls: nil, direct_domains: nil, error: "decode_failed")
        }.value
    }
}

struct TrustedPeerModel: Codable, Identifiable, Hashable, Sendable {
    let device_id: String
    let device_name: String
    let cert_fingerprint: String
    let endpoint_id: String
    let device_code: String
    let last_relay_url: String
    let last_ticket: String
    let last_connected_ms: UInt64

    var id: String { device_id }
    var formattedCode: String {
        guard device_code.count == 9 else { return device_code }
        let s = device_code
        let i3 = s.index(s.startIndex, offsetBy: 3)
        let i6 = s.index(s.startIndex, offsetBy: 6)
        return "\(s[..<i3]) \(s[i3..<i6]) \(s[i6...])"
    }
}

struct DeviceProbeQueryModel: Codable, Sendable {
    let id: String
    let target: String
    let pin: String
    let endpoint_id: String
}

struct DeviceProbeResultModel: Codable, Sendable {
    let id: String
    let online: Bool
    let via: String // "lan", "wan", or "offline"
    let remote_name: String
}

struct IdentitySnapshotModel: Codable, Sendable {
    let device_id: String
    let device_name: String
    let device_code: String
    let formatted_code: String
    let endpoint_id: String
    let cert_fingerprint: String
    let host_ticket: String
    let coord_status: String
    let trusted_peers: [TrustedPeerModel]
}

struct AppWindowBrief: Codable, Hashable, Sendable, Identifiable {
    let window_id: UInt32
    let title: String
    let is_minimized: Bool
    let is_fullscreen: Bool
    let location_hint: String

    var id: UInt32 { window_id }
}

struct RemoteAppSummary: Codable, Identifiable, Hashable, Sendable {
    let bundle_id: String
    let name: String
    let pid: UInt32
    let window_count: UInt32
    let icon_png_b64: String?
    var is_installed_only: Bool? = false
    var mru_rank: UInt32? = 0
    var windows: [AppWindowBrief]? = nil
    var english_name: String? = nil
    var cannot_quit: Bool? = false
    var zoom_steps: Int32? = 0
    var is_zoomable: Bool? = false

    var id: String { "\(bundle_id)-\(pid)" }
}

struct ControlEventMessage: Codable, Sendable {
    let type: String
    let window_id: UInt32?
    let bundle_id: String?
    let x: Float?
    let y: Float?
    let width: Float?
    let height: Float?
    let event_type: Int32?
    let button: UInt32?
    let click_count: UInt32?
    let modifiers: UInt32?
    let delta_x: Float?
    let delta_y: Float?
    let is_continuous: Bool?
    let key_code: UInt32?
    let is_down: Bool?
    let is_repeat: Bool?
    let text: String?
    let app_bundle_id: String?
    let title: String?
    let subtitle: String?
    let body: String?
    let badge_text: String?
    let kind: String?
    let hotspot_x: Float?
    let hotspot_y: Float?
    let content_hash: String?
    let clip_kind: Int32?
    let mime_type: String?
    let image_b64: String?
    let blob_id: String?
    let local_path: String?
    let filename: String?
    let received_bytes: UInt64?
    let total_bytes: UInt64?
    let transfer_state: UInt32?
    var normalized: Bool? = nil
    let link_mode: String?
    let rtt_ms: UInt32?
    let write_fps: UInt32?
    let queue_ms: UInt32?
    let write_timeouts: UInt32?
    let stream_resets: UInt32?
    let idr_nudges: UInt32?
    let remote_addr: String?
    let audio_enabled: Bool?
    let mute_host: Bool?
    let quality_mode: UInt32?
    let max_long_edge: UInt32?
    let max_fps: UInt32?
    let max_bitrate_kbps: UInt32?
    let prefer_hevc: Bool?
    let hevc_unsupported: Bool?
    let windows: [WindowTopologyItem]?
    let apps: [RemoteAppSummary]?
    let payload_json: String?

    // T6 Phased Inertial Scroll
    let scroll_phase: UInt32?
    let momentum_phase: UInt32?

    // T4 / T5 Snug Mobile Viewport & Font Zoom
    let enabled: Bool?
    let canvas_width_pt: Float?
    let canvas_height_pt: Float?
    let device_pixel_ratio: Float?
    let preferred_base_width: UInt32?
    let device_kind: String?
    let target_window_id: UInt32?
    let font_zoom_delta: Int32?
    let has_default_zoom_override: Bool?
    let default_zoom_steps: Int32?
    let height_overflow_policy: UInt32?
    let defer_restore_until_disconnect: Bool?
    let has_disconnect_grace_override: Bool?
    let disconnect_grace_secs: UInt32?
    let force_restore_all: Bool?

    // App Library & Lifecycle Actions
    let include_installed: Bool?
    let action: Int32?
    let pid: UInt32?
}

struct EncodedVideoPacket: Sendable {
    let codec: UInt8
    let flags: UInt8
    let windowID: UInt32
    let timestampUS: UInt64
    let width: UInt16
    let height: UInt16
    let data: Data
}

struct EncodedAudioPacket: Sendable {
    let codec: UInt8
    let flags: UInt8
    let channels: UInt8
    let sampleRate: UInt32
    let timestampUS: UInt64
    let data: Data
}

/// Rust can replace a connection without disconnecting its predecessor first.
/// Rotate on the callback thread, before queued MainActor work can send old media.
final class HostCaptureGeneration: @unchecked Sendable {
    private let lock = NSLock()
    private var value: UInt64 = 0

    var current: UInt64 { lock.withLock { value } }

    /// Only use for the nonblocking Rust media/topology queue writes. The Rust
    /// session lock is released before on_status advances this generation.
    func sendIfCurrent(_ session: UInt64, _ send: () -> Void) {
        lock.withLock {
            if value == session { send() }
        }
    }

    func sendIfCurrent<T>(_ session: UInt64, default defaultValue: T, _ send: () -> T) -> T {
        lock.withLock {
            value == session ? send() : defaultValue
        }
    }

    @discardableResult
    func advance() -> UInt64 {
        lock.withLock {
            value &+= 1
            return value
        }
    }
}

final class OpenUUBridge: @unchecked Sendable {
    private let runtime: OpaquePointer
    private let pathMonitor = NWPathMonitor()
    private var hasSeenInitialNetworkPath = false
    let captureGeneration = HostCaptureGeneration()
    var onControlEvent: (@Sendable (ControlEventMessage) -> Void)?
    var onVideoFrame: (@Sendable (EncodedVideoPacket) -> Void)?
    var onAudioFrame: (@Sendable (EncodedAudioPacket) -> Void)?
    var onStatus: (@Sendable (String) -> Void)?
    var onProbeResults: (@Sendable ([DeviceProbeResultModel]) -> Void)?
    var onDiagProgress: (@Sendable (String) -> Void)?
    var onDiagResult: (@Sendable (String) -> Void)?

    init(deviceName: String = Host.current().localizedName ?? "Tally-Mac",
         onNetworkChange: @escaping @Sendable () -> Void = {}) {
        guard let rt = deviceName.withCString({ openuu_runtime_create($0) }) else {
            fatalError("Failed to create DingPin transport runtime")
        }
        self.runtime = rt
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        _ = openuu_set_audio_callback(rt, openuuAudioTrampoline, ctx)

        pathMonitor.pathUpdateHandler = { [weak self] _ in
            guard let self else { return }
            if !self.hasSeenInitialNetworkPath {
                self.hasSeenInitialNetworkPath = true
                return
            }
            self.notifyNetworkChange()
            onNetworkChange()
        }
        pathMonitor.start(queue: DispatchQueue(label: "app.tally.macos.netpath", qos: .utility))
    }

    deinit {
        pathMonitor.cancel()
        openuu_cancel_diagnosis(runtime)
        _ = openuu_set_audio_callback(runtime, nil, nil)
        openuu_disconnect(runtime)
        openuu_runtime_destroy(runtime)
    }

    func notifyNetworkChange() {
        openuu_notify_network_change(runtime)
    }

    @discardableResult
    func applyRuntimeRelayAuth(
        _ token: RelayTokenResponse?,
        cloudURL: String = "",
        cloudBearerToken: String = "",
        clearRelay: Bool = false,
        clearAll: Bool = false
    ) -> Int32 {
        struct Payload: Encodable {
            let relay_url: String?
            let relay_auth_token: String?
            let relay_profile: String?
            let udp_relay_enabled: Bool?
            let udp_relay_port: Int?
            let cloud_url: String?
            let cloud_bearer_token: String?
            let clear_relay: Bool
            let clear_all: Bool
        }
        let payload = Payload(
            relay_url: token?.relayURL,
            relay_auth_token: token?.relayAuthToken,
            relay_profile: token?.relayProfile.rawValue,
            udp_relay_enabled: token?.udpRelayEnabled,
            udp_relay_port: token?.udpRelayPort,
            cloud_url: cloudURL.isEmpty ? nil : cloudURL,
            cloud_bearer_token: clearAll ? "" : (cloudBearerToken.isEmpty ? nil : cloudBearerToken),
            clear_relay: clearRelay,
            clear_all: clearAll
        )
        guard let json = try? JSONEncoder().encode(payload) else { return -4 }
        return String(decoding: json, as: UTF8.self).withCString {
            openuu_set_runtime_relay_auth_json(runtime, $0)
        }
    }

    @discardableResult
    func applyRuntimeNetworkConfig(_ net: CloudNetworkConfig) -> Int32 {
        struct Payload: Encodable {
            let coord_url: String
            let direct_domains: [String]
        }
        let payload = Payload(coord_url: net.coordURL, direct_domains: net.directDomains)
        guard let json = try? JSONEncoder().encode(payload) else { return -4 }
        return String(decoding: json, as: UTF8.self).withCString {
            openuu_set_runtime_relay_auth_json(runtime, $0)
        }
    }

    static func tailscaleAddresses() -> [String] {
        guard let json = openuu_get_tailscale_addresses_json() else { return [] }
        defer { openuu_free_string(json) }
        return (try? JSONDecoder().decode([String].self, from: Data(String(cString: json).utf8))) ?? []
    }

    static func isTailscaleConnection(_ connection: NWConnection) -> Bool {
        guard case let .hostPort(host, _)? = connection.currentPath?.localEndpoint else { return false }
        let address = String(describing: host).components(separatedBy: "%").first ?? ""
        return tailscaleAddresses().contains(address)
    }

    func startHost(port: UInt16 = 39481, preferredPIN: String? = nil, dingPin: Bool, tailscale: Bool) -> (boundPort: UInt16, pin: String)? {
        var pinBuf = [CChar](repeating: 0, count: 32)
        if let preferredPIN, !preferredPIN.isEmpty {
            let utf8 = Array(preferredPIN.utf8.prefix(31))
            for (i, b) in utf8.enumerated() {
                pinBuf[i] = CChar(bitPattern: b)
            }
        }
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        let bound = openuu_start_host_with_modes(
            runtime,
            port,
            dingPin,
            tailscale,
            &pinBuf,
            pinBuf.count,
            openuuControlTrampoline,
            openuuVideoTrampoline,
            openuuStatusTrampoline,
            ctx
        )
        guard bound > 0 else { return nil }
        let bytes = pinBuf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
        let pin = String(decoding: bytes, as: UTF8.self)
        return (bound, pin)
    }

    func startDiscovery() {
        _ = openuu_start_discovery(runtime)
    }

    func listPeers() -> [DiscoveredPeer] {
        guard let cstr = openuu_list_peers_json(runtime) else { return [] }
        defer { openuu_free_string(cstr) }
        let json = String(cString: cstr)
        guard let data = json.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([DiscoveredPeer].self, from: data)) ?? []
    }

    func connectClient(hostIP: String, port: UInt16, pin: String) -> Bool {
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        let rc = hostIP.withCString { ipPtr in
            pin.withCString { pinPtr in
                openuu_connect_client(
                    runtime,
                    ipPtr,
                    port,
                    pinPtr,
                    openuuControlTrampoline,
                    openuuVideoTrampoline,
                    openuuStatusTrampoline,
                    ctx
                )
            }
        }
        return rc == 0
    }

    func connectSmart(target: String, defaultPort: UInt16 = 39481, pin: String) -> Bool {
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        let rc = target.withCString { targetPtr in
            pin.withCString { pinPtr in
                openuu_connect_smart(
                    runtime,
                    targetPtr,
                    defaultPort,
                    pinPtr,
                    openuuControlTrampoline,
                    openuuVideoTrampoline,
                    openuuStatusTrampoline,
                    ctx
                )
            }
        }
        return rc == 0
    }

    func getIdentitySnapshot() -> IdentitySnapshotModel? {
        guard let cstr = openuu_get_identity_json(runtime) else { return nil }
        defer { openuu_free_string(cstr) }
        let json = String(cString: cstr)
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(IdentitySnapshotModel.self, from: data)
    }

    @discardableResult
    func setDirectOnly(_ enabled: Bool) -> Bool {
        let json = "{\"direct_only_no_relay\":\(enabled)}"
        return json.withCString { ptr in
            openuu_set_wan_config_json(runtime, ptr) == 0
        }
    }

    @discardableResult
    func removeTrustedPeer(deviceID: String) -> Bool {
        deviceID.withCString { ptr in
            openuu_remove_trusted_peer(runtime, ptr) == 0
        }
    }

    func generateAccessCode(strongAlphanumeric: Bool) -> String {
        guard let cstr = openuu_generate_access_code(strongAlphanumeric) else {
            return String(format: "%06d", Int.random(in: 0...999999))
        }
        defer { openuu_free_string(cstr) }
        return String(cString: cstr)
    }

    func probeDevicesOnline(_ queries: [DeviceProbeQueryModel]) {
        guard !queries.isEmpty,
              let data = try? JSONEncoder().encode(queries),
              let json = String(data: data, encoding: .utf8) else { return }
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        json.withCString { ptr in
            _ = openuu_probe_devices_online(runtime, ptr, openuuProbeTrampoline, ctx)
        }
    }

    func disconnect() {
        openuu_disconnect(runtime)
    }

    func stopHost() {
        openuu_stop_host(runtime)
    }

    func videoEncodeBudget(windowID: UInt32) -> (shouldDefer: Bool, maxKbps: Int) {
        var cap: UInt32 = 0
        let result = openuu_video_encode_budget(runtime, windowID, &cap)
        return (result == 1, Int(cap))
    }

    func sendVideoFrame(
        codec: UInt8,
        flags: UInt8,
        windowID: UInt32,
        timestampUS: UInt64,
        width: UInt16,
        height: UInt16,
        data: Data
    ) -> Bool {
        data.withUnsafeBytes { rawBuf in
            guard let ptr = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return false }
            return openuu_send_video_frame(
                runtime,
                codec,
                flags,
                windowID,
                timestampUS,
                width,
                height,
                ptr,
                data.count
            ) == 0
        }
    }

    func sendAudioFrame(
        codec: UInt8,
        flags: UInt8,
        channels: UInt8,
        sampleRate: UInt32,
        timestampUS: UInt64,
        data: Data
    ) {
        data.withUnsafeBytes { rawBuf in
            guard let ptr = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return }
            _ = openuu_send_audio_frame(
                runtime,
                codec,
                flags,
                channels,
                sampleRate,
                timestampUS,
                ptr,
                data.count
            )
        }
    }

    func sendAudioControl(enabled: Bool, muteHost: Bool) {
        _ = openuu_send_audio_control(runtime, enabled, muteHost)
    }

    func sendStreamQuality(
        qualityMode: UInt32,
        maxLongEdge: UInt32 = 0,
        maxFPS: UInt32 = 0,
        maxBitrateKbps: UInt32 = 0,
        preferHEVC: Bool = true,
        hevcUnsupported: Bool = false
    ) {
        _ = openuu_send_stream_quality(
            runtime,
            qualityMode,
            maxLongEdge,
            maxFPS,
            maxBitrateKbps,
            preferHEVC && !hevcUnsupported,
            hevcUnsupported
        )
    }

    func sendMouse(
        windowID: UInt32,
        x: Float,
        y: Float,
        type: UInt8,
        button: UInt32 = 0,
        clickCount: UInt32 = 1,
        modifiers: UInt32 = 0
    ) {
        _ = openuu_send_mouse_event(runtime, windowID, x, y, type, button, clickCount, modifiers)
    }

    func sendScroll(
        windowID: UInt32,
        x: Float,
        y: Float,
        deltaX: Float,
        deltaY: Float,
        isContinuous: Bool,
        modifiers: UInt32,
        scrollPhase: UInt32 = 0,
        momentumPhase: UInt32 = 0
    ) {
        if scrollPhase != 0 || momentumPhase != 0 {
            _ = openuu_send_scroll_event_phased(
                runtime,
                windowID,
                x,
                y,
                deltaX,
                deltaY,
                isContinuous,
                modifiers,
                scrollPhase,
                momentumPhase
            )
        } else {
            _ = openuu_send_scroll_event(runtime, windowID, x, y, deltaX, deltaY, isContinuous, modifiers)
        }
    }

    func updateHostDiagState(
        activeStreams: UInt32,
        targetFPS: UInt32,
        dynamicResolutionEnabled: Bool,
        hasScreenPermission: Bool,
        hasInputPermission: Bool
    ) {
        _ = openuu_update_host_diag_state(
            runtime,
            activeStreams,
            targetFPS,
            dynamicResolutionEnabled,
            hasScreenPermission,
            hasInputPermission
        )
    }

    func diagnoseActiveSession(
        onProgress: @escaping @Sendable (String) -> Void,
        onResult: @escaping @Sendable (String) -> Void
    ) -> Bool {
        self.onDiagProgress = onProgress
        self.onDiagResult = onResult
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        return openuu_diagnose_active_session(
            runtime,
            openuuDiagProgressTrampoline,
            openuuDiagResultTrampoline,
            ctx
        ) == 0
    }

    func diagnoseTarget(
        target: String,
        defaultPort: UInt16 = 39481,
        pin: String,
        onProgress: @escaping @Sendable (String) -> Void,
        onResult: @escaping @Sendable (String) -> Void
    ) -> Bool {
        self.onDiagProgress = onProgress
        self.onDiagResult = onResult
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        return target.withCString { targetPtr in
            pin.withCString { pinPtr in
                openuu_diagnose_target(
                    runtime,
                    targetPtr,
                    defaultPort,
                    pinPtr,
                    openuuDiagProgressTrampoline,
                    openuuDiagResultTrampoline,
                    ctx
                ) == 0
            }
        }
    }

    func cancelDiagnosis() {
        openuu_cancel_diagnosis(runtime)
    }

    func sendMobileViewport(
        enabled: Bool,
        canvasWidthPt: Float,
        canvasHeightPt: Float,
        devicePixelRatio: Float,
        preferredBaseWidth: UInt32,
        deviceKind: String,
        targetWindowID: UInt32,
        fontZoomDelta: Int32,
        hasDefaultZoomOverride: Bool,
        defaultZoomSteps: Int32,
        heightOverflowPolicy: UInt32,
        deferRestoreUntilDisconnect: Bool,
        hasDisconnectGraceOverride: Bool,
        disconnectGraceSecs: UInt32,
        forceRestoreAll: Bool
    ) -> Bool {
        deviceKind.withCString { kindPtr in
            openuu_send_mobile_viewport(
                runtime,
                enabled,
                canvasWidthPt,
                canvasHeightPt,
                devicePixelRatio,
                preferredBaseWidth,
                kindPtr,
                targetWindowID,
                fontZoomDelta,
                hasDefaultZoomOverride,
                defaultZoomSteps,
                heightOverflowPolicy,
                deferRestoreUntilDisconnect,
                hasDisconnectGraceOverride,
                disconnectGraceSecs,
                forceRestoreAll
            ) == 0
        }
    }

    func sendAppAction(
        action: Int32,
        bundleID: String,
        pid: UInt32 = 0,
        windowID: UInt32 = 0
    ) -> Bool {
        bundleID.withCString { bidPtr in
            openuu_send_app_action(runtime, action, bidPtr, pid, windowID) == 0
        }
    }

    func sendKey(
        windowID: UInt32,
        keyCode: UInt32,
        isDown: Bool,
        isRepeat: Bool,
        modifiers: UInt32
    ) {
        _ = openuu_send_key_event(runtime, windowID, keyCode, isDown, isRepeat, modifiers)
    }

    func sendTextCommit(windowID: UInt32, text: String) {
        text.withCString { ptr in
            _ = openuu_send_text_commit(runtime, windowID, ptr)
        }
    }

    func requestKeyframe(windowID: UInt32) {
        _ = openuu_request_keyframe(runtime, windowID)
    }

    func sendResizeWindow(windowID: UInt32, width: Float, height: Float) {
        _ = openuu_send_resize_window(runtime, windowID, width, height)
    }

    func sendClipboardText(hash: String, text: String) {
        hash.withCString { hashPtr in
            text.withCString { textPtr in
                _ = openuu_send_clipboard_text(runtime, hashPtr, textPtr)
            }
        }
    }

    func sendClipboardImage(hash: String, mimeType: String, data: Data) {
        hash.withCString { hashPtr in
            mimeType.withCString { mimePtr in
                data.withUnsafeBytes { rawBuf in
                    guard let ptr = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return }
                    _ = openuu_send_clipboard_image(runtime, hashPtr, mimePtr, ptr, data.count)
                }
            }
        }
    }

    func sendNotification(bundleID: String, title: String, subtitle: String, body: String, timestampMS: UInt64 = UInt64(Date().timeIntervalSince1970 * 1000)) {
        bundleID.withCString { bidPtr in
            title.withCString { titlePtr in
                subtitle.withCString { subPtr in
                    body.withCString { bodyPtr in
                        _ = openuu_send_notification(runtime, bidPtr, titlePtr, subPtr, bodyPtr, timestampMS)
                    }
                }
            }
        }
    }

    func sendBadgeUpdate(bundleID: String, badgeText: String) {
        bundleID.withCString { bidPtr in
            badgeText.withCString { badgePtr in
                _ = openuu_send_badge_update(runtime, bidPtr, badgePtr)
            }
        }
    }

    func sendFileBlob(windowID: UInt32, x: Float, y: Float, fileURL: URL) {
        let blobID = UUID().uuidString
        let filename = fileURL.lastPathComponent
        let localPath = fileURL.path
        blobID.withCString { blobPtr in
            filename.withCString { namePtr in
                localPath.withCString { pathPtr in
                    _ = openuu_send_file_blob(runtime, windowID, x, y, blobPtr, namePtr, pathPtr)
                }
            }
        }
    }

    func sendCursorUpdate(kind: String) {
        kind.withCString { ptr in
            _ = openuu_send_cursor_update(runtime, ptr, nil, 0, 0, 0)
        }
    }

    func sendWindowTopology(_ items: [WindowTopologyItem]) {
        guard let data = try? JSONEncoder().encode(items),
              let json = String(data: data, encoding: .utf8) else { return }
        json.withCString { ptr in
            _ = openuu_send_window_topology_json(runtime, ptr)
        }
    }

    func requestAppList() {
        _ = openuu_request_app_list(runtime)
    }

    func sendAppList(_ apps: [RemoteAppSummary]) {
        guard let data = try? JSONEncoder().encode(apps),
              let json = String(data: data, encoding: .utf8) else { return }
        json.withCString { ptr in
            _ = openuu_send_app_list_json(runtime, ptr)
        }
    }

    func startRemoteSession(bundleID: String, windowID: UInt32 = 0) {
        bundleID.withCString { ptr in
            _ = openuu_start_remote_session(runtime, ptr, windowID)
        }
    }

    func stopRemoteSession(windowID: UInt32) {
        _ = openuu_stop_remote_session(runtime, windowID)
    }

    @discardableResult
    func sendDingPinExt(kind: String, payloadJSON: String) -> Int32 {
        kind.withCString { kPtr in
            payloadJSON.withCString { pPtr in
                openuu_send_dingpin_ext(runtime, kPtr, pPtr)
            }
        }
    }

    static func cancelIncomingBlob(blobID: String) {
        blobID.withCString { ptr in
            _ = openuu_cancel_file_blob(ptr)
        }
    }
}

private func openuuControlTrampoline(ctx: UnsafeMutableRawPointer?, jsonPtr: UnsafePointer<CChar>?) {
    guard let ctx, let jsonPtr else { return }
    let bridge = Unmanaged<OpenUUBridge>.fromOpaque(ctx).takeUnretainedValue()
    let str = String(cString: jsonPtr)
    if let data = str.data(using: .utf8),
       let msg = try? JSONDecoder().decode(ControlEventMessage.self, from: data) {
        bridge.onControlEvent?(msg)
    }
}

private func openuuVideoTrampoline(
    ctx: UnsafeMutableRawPointer?,
    codec: UInt8,
    flags: UInt8,
    windowID: UInt32,
    timestampUS: UInt64,
    width: UInt16,
    height: UInt16,
    dataPtr: UnsafePointer<UInt8>?,
    dataLen: Int
) {
    guard let ctx, let dataPtr, dataLen > 0 else { return }
    let bridge = Unmanaged<OpenUUBridge>.fromOpaque(ctx).takeUnretainedValue()
    let payload = Data(bytes: dataPtr, count: dataLen)
    let packet = EncodedVideoPacket(
        codec: codec,
        flags: flags,
        windowID: windowID,
        timestampUS: timestampUS,
        width: width,
        height: height,
        data: payload
    )
    bridge.onVideoFrame?(packet)
}

private func openuuAudioTrampoline(
    ctx: UnsafeMutableRawPointer?,
    codec: UInt8,
    flags: UInt8,
    channels: UInt8,
    sampleRate: UInt32,
    timestampUS: UInt64,
    dataPtr: UnsafePointer<UInt8>?,
    dataLen: Int
) {
    guard let ctx, let dataPtr, dataLen > 0 else { return }
    let bridge = Unmanaged<OpenUUBridge>.fromOpaque(ctx).takeUnretainedValue()
    let payload = Data(bytes: dataPtr, count: dataLen)
    let packet = EncodedAudioPacket(
        codec: codec,
        flags: flags,
        channels: channels,
        sampleRate: sampleRate,
        timestampUS: timestampUS,
        data: payload
    )
    bridge.onAudioFrame?(packet)
}

private func openuuDiagProgressTrampoline(ctx: UnsafeMutableRawPointer?, msgPtr: UnsafePointer<CChar>?) {
    guard let ctx, let msgPtr else { return }
    let bridge = Unmanaged<OpenUUBridge>.fromOpaque(ctx).takeUnretainedValue()
    bridge.onDiagProgress?(String(cString: msgPtr))
}

private func openuuDiagResultTrampoline(ctx: UnsafeMutableRawPointer?, jsonPtr: UnsafePointer<CChar>?) {
    guard let ctx, let jsonPtr else { return }
    let bridge = Unmanaged<OpenUUBridge>.fromOpaque(ctx).takeUnretainedValue()
    bridge.onDiagResult?(String(cString: jsonPtr))
}

private func openuuStatusTrampoline(ctx: UnsafeMutableRawPointer?, statusPtr: UnsafePointer<CChar>?) {
    guard let ctx, let statusPtr else { return }
    let bridge = Unmanaged<OpenUUBridge>.fromOpaque(ctx).takeUnretainedValue()
    let msg = String(cString: statusPtr)
    if msg.hasPrefix("client connected:") || msg == "client disconnected" {
        bridge.captureGeneration.advance()
    }
    bridge.onStatus?(msg)
}

private func openuuProbeTrampoline(ctx: UnsafeMutableRawPointer?, jsonPtr: UnsafePointer<CChar>?) {
    guard let ctx, let jsonPtr else { return }
    let bridge = Unmanaged<OpenUUBridge>.fromOpaque(ctx).takeUnretainedValue()
    let str = String(cString: jsonPtr)
    if let data = str.data(using: .utf8),
       let items = try? JSONDecoder().decode([DeviceProbeResultModel].self, from: data) {
        bridge.onProbeResults?(items)
    }
}
