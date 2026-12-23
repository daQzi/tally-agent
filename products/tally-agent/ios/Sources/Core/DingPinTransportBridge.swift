#if canImport(CDingPinTransport)
import CDingPinTransport
#endif
import Foundation
import Network
import UIKit
import VideoToolbox

struct NetworkOperationsSettings: Codable, Equatable, Sendable {
    var coord_url: String
    var relay_url: String
    var relay_auth_token = ""

    static var defaults: Self {
        let endpoints = DingPinTransportBridge.managedNetworkEndpoints
        return Self(coord_url: endpoints.coord_url, relay_url: endpoints.relay_url)
    }

    static func load() -> Self {
        #if canImport(CDingPinTransport)
        if let raw = DingPinTransportBridge.configDirectory.path.withCString({ openuu_get_network_override_json($0) }) {
            defer { openuu_free_string(raw) }
            if let saved = try? JSONDecoder().decode(Self.self, from: Data(String(cString: raw).utf8)) {
                return saved
            }
        }
        #endif
        return defaults
    }

    func save() -> Int32 {
        #if canImport(CDingPinTransport)
        guard let json = try? JSONEncoder().encode(self) else { return -4 }
        return DingPinTransportBridge.configDirectory.path.withCString { directory in
            String(decoding: json, as: UTF8.self).withCString {
                openuu_set_network_override_json(directory, $0)
            }
        }
        #else
        return -4
        #endif
    }

    func checkConnectivity() async -> Int32 {
        #if canImport(CDingPinTransport)
        return await Task.detached(priority: .utility) {
            guard let json = try? JSONEncoder().encode(self) else { return Int32(-4) }
            return String(decoding: json, as: UTF8.self).withCString { openuu_check_network_endpoints($0) }
        }.value
        #else
        return -4
        #endif
    }
}

public struct EncodedVideoPacket: Sendable {
    public let codec: UInt8
    public let flags: UInt8
    public let windowID: UInt32
    public let timestampUS: UInt64
    public let width: UInt16
    public let height: UInt16
    public let data: Data
}

public struct EncodedAudioPacket: Sendable {
    public let codec: UInt8
    public let flags: UInt8
    public let channels: UInt8
    public let sampleRate: UInt32
    public let timestampUS: UInt64
    public let data: Data
}

/// Safe Swift bridge over the compiled `DingPinTransport.xcframework` (`CDingPinTransport`) C FFI.
public final class DingPinTransportBridge: @unchecked Sendable {
    fileprivate static var configDirectory: URL {
        let fm = FileManager.default
        let directory = fm.urls(for: .documentDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        return directory.appendingPathComponent("DingPinTransport", isDirectory: true)
    }

    #if canImport(CDingPinTransport)
    private let runtime: OpaquePointer
    #else
    private var runtime: UnsafeMutableRawPointer?
    #endif

    private let pathMonitor = NWPathMonitor()
    private var probeCallbackBox: ProbeCallbackBox?

    public var onControlEvent: ((ControlEventMessage) -> Void)?
    public var onVideoFrame: ((EncodedVideoPacket) -> Void)?
    public var onAudioFrame: ((EncodedAudioPacket) -> Void)?
    public var onStatus: ((String) -> Void)?
    public var onDiagProgress: (@Sendable (String) -> Void)?
    public var onDiagResult: (@Sendable (String) -> Void)?

    public init?(deviceName: String? = nil) {
        let fm = FileManager.default
        let cacheRoot = fm.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory

        let cfgURL = Self.configDirectory
        let cacheURL = cacheRoot.appendingPathComponent("DingPinTransport", isDirectory: true)
        try? fm.createDirectory(at: cfgURL, withIntermediateDirectories: true)
        try? fm.createDirectory(at: cacheURL, withIntermediateDirectories: true)

        let rawName = deviceName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = (rawName?.isEmpty == false ? rawName : nil) ?? UIDevice.current.name

        #if canImport(CDingPinTransport)
        cfgURL.path.withCString { cfgPtr in
            cacheURL.path.withCString { cachePtr in
                _ = openuu_set_app_dirs(cfgPtr, cachePtr)
            }
        }

        let created: OpaquePointer? = resolvedName.withCString { namePtr in
            cfgURL.path.withCString { cfgPtr in
                openuu_runtime_create_with_dir(namePtr, cfgPtr)
            }
        }
        guard let rt = created else { return nil }
        self.runtime = rt

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        _ = openuu_set_audio_callback(rt, audioTrampoline, selfPtr)
        #else
        self.runtime = nil
        return nil
        #endif

        pathMonitor.pathUpdateHandler = { [weak self] _ in
            self?.notifyNetworkChange()
        }
        pathMonitor.start(queue: DispatchQueue(label: "app.tally.ios.netpath", qos: .utility))
    }

    deinit {
        pathMonitor.cancel()
        #if canImport(CDingPinTransport)
        _ = openuu_set_audio_callback(runtime, nil, nil)
        openuu_runtime_destroy(runtime)
        #endif
    }

    @discardableResult
    public func startDiscovery() -> Bool {
        #if canImport(CDingPinTransport)
        return openuu_browse_lan(runtime) == 0
        #else
        return false
        #endif
    }

    public func stopDiscovery() {
        #if canImport(CDingPinTransport)
        _ = openuu_stop_browsing_lan(runtime)
        #endif
    }

    public func listPeers() -> [DiscoveredPeerModel] {
        #if canImport(CDingPinTransport)
        guard let jsonPtr = openuu_list_peers_json(runtime) else { return [] }
        defer { openuu_free_string(jsonPtr) }
        let jsonStr = String(cString: jsonPtr)
        guard let data = jsonStr.data(using: .utf8),
              let list = try? JSONDecoder().decode([DiscoveredPeerModel].self, from: data)
        else {
            return []
        }
        return list
        #else
        return []
        #endif
    }

    @discardableResult
    public func connectClient(hostIP: String, port: UInt16, pin: String) -> Bool {
        #if canImport(CDingPinTransport)
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let rc = hostIP.withCString { ipPtr in
            pin.withCString { pinPtr in
                openuu_connect_client(
                    runtime,
                    ipPtr,
                    port,
                    pinPtr,
                    controlTrampoline,
                    videoTrampoline,
                    statusTrampoline,
                    selfPtr
                )
            }
        }
        return rc == 0
        #else
        return false
        #endif
    }

    @discardableResult
    func connect(_ entry: DeviceBookEntry) -> Bool {
        #if canImport(CDingPinTransport)
        guard let options = try? JSONEncoder().encode(entry.connectionOptions) else { return false }
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        return entry.connectionTarget.withCString { target in
            entry.savedPin.withCString { pin in
                String(decoding: options, as: UTF8.self).withCString { json in
                    openuu_connect_in_mode(runtime, target, UInt16(clamping: entry.port), pin, json,
                                           controlTrampoline, videoTrampoline, statusTrampoline, selfPtr) == 0
                }
            }
        }
        #else
        return false
        #endif
    }

    static func hasTailscaleAddress() -> Bool {
        #if canImport(CDingPinTransport)
        guard let json = openuu_get_tailscale_addresses_json() else { return false }
        defer { openuu_free_string(json) }
        return String(cString: json) != "[]"
        #else
        return false
        #endif
    }

    public func notifyNetworkChange() {
        #if canImport(CDingPinTransport)
        openuu_notify_network_change(runtime)
        #endif
    }

    public func getIdentitySnapshot() -> IdentitySnapshotModel? {
        #if canImport(CDingPinTransport)
        guard let jsonPtr = openuu_get_identity_json(runtime) else { return nil }
        defer { openuu_free_string(jsonPtr) }
        let str = String(cString: jsonPtr)
        guard let data = str.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(IdentitySnapshotModel.self, from: data)
        #else
        return nil
        #endif
    }

    public static let managedNetworkEndpoints: ManagedNetworkEndpoints = {
        #if canImport(CDingPinTransport)
        if let raw = openuu_get_managed_wan_config_json() {
            defer { openuu_free_string(raw) }
            if let endpoints = try? JSONDecoder().decode(ManagedNetworkEndpoints.self, from: Data(String(cString: raw).utf8)) {
                return endpoints
            }
        }
        #endif
        return ManagedNetworkEndpoints()
    }()

    public static func fetchSelfHostedBootstrap(coordURL: String) async -> SelfHostedBootstrapResult {
        #if canImport(CDingPinTransport)
        return await Task.detached(priority: .userInitiated) {
            let trimmed = coordURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let raw = trimmed.withCString({ openuu_fetch_selfhosted_bootstrap_json($0) }) else {
                return SelfHostedBootstrapResult(ok: false, coord_url: nil, relay_urls: nil, direct_domains: nil, error: "null_response")
            }
            defer { openuu_free_string(raw) }
            return (try? JSONDecoder().decode(SelfHostedBootstrapResult.self, from: Data(String(cString: raw).utf8)))
                ?? SelfHostedBootstrapResult(ok: false, coord_url: nil, relay_urls: nil, direct_domains: nil, error: "decode_failed")
        }.value
        #else
        return SelfHostedBootstrapResult(ok: false, coord_url: nil, relay_urls: nil, direct_domains: nil, error: "transport_unavailable")
        #endif
    }

    public static let cloudConfig: MobileCloudConfig = {
        #if canImport(CDingPinTransport)
        if let raw = openuu_get_cloud_config_json() {
            defer { openuu_free_string(raw) }
            if let cfg = try? JSONDecoder().decode(MobileCloudConfig.self, from: Data(String(cString: raw).utf8)) {
                return cfg
            }
        }
        #endif
        return MobileCloudConfig()
    }()

    public static func verifyEd25519(pubkeyB64: String, payloadB64: String, signatureB64: String) -> Bool {
        #if canImport(CDingPinTransport)
        return pubkeyB64.withCString { pk in
            payloadB64.withCString { payload in
                signatureB64.withCString { sig in
                    openuu_verify_ed25519_b64(pk, payload, sig) == 1
                }
            }
        }
        #else
        return false
        #endif
    }

    public struct CloudHTTPWireResult: Decodable, Sendable {
        public let status: Int
        public let body: String
        public let error: String
    }

    public static func cloudHTTPRequest(
        method: String,
        url: String,
        headers: [String: String] = [:],
        body: String? = nil,
        timeoutMs: Int = 15_000
    ) async -> CloudHTTPWireResult {
        #if canImport(CDingPinTransport)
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
        #else
        return CloudHTTPWireResult(status: 0, body: "", error: "transport_unavailable")
        #endif
    }

    @discardableResult
    public func setRuntimeRelayAuth(_ token: MobileRelayTokenResponse?, clearRelay: Bool = false, clearAll: Bool = false) -> Bool {
        #if canImport(CDingPinTransport)
        struct WirePayload: Encodable {
            let relay_url: String?
            let relay_auth_token: String?
            let relay_profile: String?
            let udp_relay_enabled: Bool?
            let udp_relay_port: Int?
            let clear_relay: Bool
            let clear_all: Bool
        }
        let wire = WirePayload(
            relay_url: token?.relayURL,
            relay_auth_token: token?.relayAuthToken,
            relay_profile: token?.relayProfile.rawValue,
            udp_relay_enabled: token?.udpRelayEnabled,
            udp_relay_port: token?.udpRelayPort,
            clear_relay: clearRelay,
            clear_all: clearAll
        )
        guard let data = try? JSONEncoder().encode(wire),
              let json = String(data: data, encoding: .utf8)
        else { return false }
        return json.withCString { ptr in
            openuu_set_runtime_relay_auth_json(runtime, ptr) == 0
        }
        #else
        return false
        #endif
    }

    @discardableResult
    public func setRuntimeNetworkConfig(coordURL: String, directDomains: [String]) -> Bool {
        #if canImport(CDingPinTransport)
        struct WirePayload: Encodable {
            let coord_url: String
            let direct_domains: [String]
        }
        let wire = WirePayload(coord_url: coordURL, direct_domains: directDomains)
        guard let data = try? JSONEncoder().encode(wire),
              let json = String(data: data, encoding: .utf8)
        else { return false }
        return json.withCString { ptr in
            openuu_set_runtime_relay_auth_json(runtime, ptr) == 0
        }
        #else
        return false
        #endif
    }

    @discardableResult
    public func setDirectOnly(_ enabled: Bool) -> Bool {
        #if canImport(CDingPinTransport)
        let json = "{\"direct_only_no_relay\":\(enabled)}"
        return json.withCString { ptr in
            openuu_set_wan_config_json(runtime, ptr) == 0
        }
        #else
        return false
        #endif
    }

    @discardableResult
    public func removeTrustedPeer(deviceID: String) -> Bool {
        #if canImport(CDingPinTransport)
        return deviceID.withCString { ptr in
            openuu_remove_trusted_peer(runtime, ptr) >= 0
        }
        #else
        return false
        #endif
    }

    public func probeDevicesOnline(_ queries: [DeviceProbeQueryModel], completion: @escaping ([DeviceProbeResultModel]) -> Void) {
        #if canImport(CDingPinTransport)
        guard !queries.isEmpty,
              let data = try? JSONEncoder().encode(queries),
              let json = String(data: data, encoding: .utf8)
        else {
            completion([])
            return
        }
        let box = ProbeCallbackBox(completion: completion)
        probeCallbackBox = box
        let ctxPtr = Unmanaged.passRetained(box).toOpaque()
        let rc = json.withCString { ptr in
            openuu_probe_devices_online(runtime, ptr, probeTrampoline, ctxPtr)
        }
        if rc != 0 {
            Unmanaged<ProbeCallbackBox>.fromOpaque(ctxPtr).release()
            completion([])
        }
        #else
        completion([])
        #endif
    }

    public func disconnect() {
        #if canImport(CDingPinTransport)
        openuu_disconnect(runtime)
        #endif
    }

    public func sendAudioControl(enabled: Bool, muteHost: Bool) {
        #if canImport(CDingPinTransport)
        _ = openuu_send_audio_control(runtime, enabled, muteHost)
        #endif
    }

    public func sendStreamQuality(
        preset: StreamQualityPreset,
        link: LinkQualityState,
        disableHEVC: Bool = false,
        highRefreshEnabled: Bool = false
    ) {
        #if canImport(CDingPinTransport)
        let resolved = preset.resolve(for: link, highRefreshEnabled: highRefreshEnabled)
        _ = openuu_send_stream_quality(
            runtime,
            preset.modeCode,
            resolved.maxLongEdge,
            resolved.maxFPS,
            resolved.maxBitrateKbps,
            resolved.preferHEVC,
            disableHEVC || !VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
        )
        #endif
    }

    public func sendMouseEvent(
        windowID: UInt32,
        x: Float,
        y: Float,
        eventType: UInt8,
        button: UInt32,
        clickCount: UInt32,
        modifiers: UInt32
    ) {
        #if canImport(CDingPinTransport)
        _ = openuu_send_mouse_event(runtime, windowID, x, y, eventType, button, clickCount, modifiers)
        #endif
    }

    public func sendScrollEvent(
        windowID: UInt32,
        x: Float,
        y: Float,
        deltaX: Float,
        deltaY: Float,
        isContinuous: Bool = true,
        modifiers: UInt32 = 0
    ) {
        #if canImport(CDingPinTransport)
        _ = openuu_send_scroll_event(runtime, windowID, x, y, deltaX, deltaY, isContinuous, modifiers)
        #endif
    }

    public func sendScrollEventPhased(
        windowID: UInt32,
        x: Float,
        y: Float,
        deltaX: Float,
        deltaY: Float,
        isContinuous: Bool = true,
        modifiers: UInt32 = 0,
        scrollPhase: UInt32 = 0,
        momentumPhase: UInt32 = 0
    ) {
        #if canImport(CDingPinTransport)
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
        #endif
    }

    @discardableResult
    public func sendMobileViewport(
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
        #if canImport(CDingPinTransport)
        return deviceKind.withCString { kindPtr in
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
        #else
        return false
        #endif
    }

    public func diagnoseActiveSession(
        onProgress: @escaping @Sendable (String) -> Void,
        onResult: @escaping @Sendable (String) -> Void
    ) -> Bool {
        #if canImport(CDingPinTransport)
        self.onDiagProgress = onProgress
        self.onDiagResult = onResult
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        return openuu_diagnose_active_session(
            runtime,
            diagProgressTrampoline,
            diagResultTrampoline,
            ctx
        ) == 0
        #else
        return false
        #endif
    }

    func diagnoseTarget(
        _ entry: DeviceBookEntry,
        onProgress: @escaping @Sendable (String) -> Void,
        onResult: @escaping @Sendable (String) -> Void
    ) -> Bool {
        #if canImport(CDingPinTransport)
        guard let options = try? JSONEncoder().encode(entry.connectionOptions) else { return false }
        self.onDiagProgress = onProgress
        self.onDiagResult = onResult
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        return entry.connectionTarget.withCString { target in
            entry.savedPin.withCString { pin in
                String(decoding: options, as: UTF8.self).withCString { json in
                    openuu_diagnose_target_in_mode(runtime, target, UInt16(clamping: entry.port), pin, json,
                                                   diagProgressTrampoline, diagResultTrampoline, ctx) == 0
                }
            }
        }
        #else
        return false
        #endif
    }

    public func cancelDiagnosis() {
        #if canImport(CDingPinTransport)
        openuu_cancel_diagnosis(runtime)
        #endif
    }

    public func sendKeyEvent(
        windowID: UInt32,
        keyCode: UInt32,
        isDown: Bool,
        isRepeat: Bool = false,
        modifiers: UInt32 = 0
    ) {
        #if canImport(CDingPinTransport)
        _ = openuu_send_key_event(runtime, windowID, keyCode, isDown, isRepeat, modifiers)
        #endif
    }

    public func sendTextCommit(windowID: UInt32, text: String) {
        #if canImport(CDingPinTransport)
        text.withCString { ptr in
            _ = openuu_send_text_commit(runtime, windowID, ptr)
        }
        #endif
    }

    public func requestKeyframe(windowID: UInt32) {
        #if canImport(CDingPinTransport)
        _ = openuu_request_keyframe(runtime, windowID)
        #endif
    }

    public func sendResizeWindow(windowID: UInt32, width: Float, height: Float) {
        #if canImport(CDingPinTransport)
        _ = openuu_send_resize_window(runtime, windowID, width, height)
        #endif
    }

    public func sendClipboardText(hash: String, text: String) {
        #if canImport(CDingPinTransport)
        hash.withCString { hPtr in
            text.withCString { tPtr in
                _ = openuu_send_clipboard_text(runtime, hPtr, tPtr)
            }
        }
        #endif
    }

    public func requestAppList(includeInstalled: Bool = false) {
        #if canImport(CDingPinTransport)
        if includeInstalled {
            _ = openuu_request_app_list_ex(runtime, true)
        } else {
            _ = openuu_request_app_list(runtime)
        }
        #endif
    }

    @discardableResult
    public func sendAppAction(
        action: Int32,
        bundleID: String,
        pid: UInt32 = 0,
        windowID: UInt32 = 0
    ) -> Bool {
        #if canImport(CDingPinTransport)
        return bundleID.withCString { bidPtr in
            openuu_send_app_action(runtime, action, bidPtr, pid, windowID) == 0
        }
        #else
        return false
        #endif
    }

    @discardableResult
    public func startRemoteSession(bundleID: String, windowID: UInt32 = 0) -> Bool {
        #if canImport(CDingPinTransport)
        return bundleID.withCString { openuu_start_remote_session(runtime, $0, windowID) == 0 }
        #else
        return false
        #endif
    }

    public func stopRemoteSession(windowID: UInt32) {
        #if canImport(CDingPinTransport)
        _ = openuu_stop_remote_session(runtime, windowID)
        #endif
    }

    @discardableResult
    public func sendDingPinExt(kind: String, payloadJSON: String) -> Bool {
        #if canImport(CDingPinTransport)
        let rc = kind.withCString { kPtr in
            payloadJSON.withCString { pPtr in
                openuu_send_dingpin_ext(runtime, kPtr, pPtr)
            }
        }
        return rc == 0
        #else
        return false
        #endif
    }
}

private final class ProbeCallbackBox {
    let completion: ([DeviceProbeResultModel]) -> Void
    init(completion: @escaping ([DeviceProbeResultModel]) -> Void) {
        self.completion = completion
    }
}

private func controlTrampoline(ctx: UnsafeMutableRawPointer?, jsonPtr: UnsafePointer<CChar>?) {
    guard let ctx, let jsonPtr else { return }
    let bridge = Unmanaged<DingPinTransportBridge>.fromOpaque(ctx).takeUnretainedValue()
    let str = String(cString: jsonPtr)
    guard let data = str.data(using: .utf8),
          let msg = try? JSONDecoder().decode(ControlEventMessage.self, from: data)
    else { return }
    bridge.onControlEvent?(msg)
}

private func videoTrampoline(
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
    let bridge = Unmanaged<DingPinTransportBridge>.fromOpaque(ctx).takeUnretainedValue()
    let payload = Data(bytes: dataPtr, count: dataLen)
    bridge.onVideoFrame?(
        EncodedVideoPacket(
            codec: codec,
            flags: flags,
            windowID: windowID,
            timestampUS: timestampUS,
            width: width,
            height: height,
            data: payload
        )
    )
}

private func audioTrampoline(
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
    let bridge = Unmanaged<DingPinTransportBridge>.fromOpaque(ctx).takeUnretainedValue()
    let payload = Data(bytes: dataPtr, count: dataLen)
    bridge.onAudioFrame?(
        EncodedAudioPacket(
            codec: codec,
            flags: flags,
            channels: channels,
            sampleRate: sampleRate,
            timestampUS: timestampUS,
            data: payload
        )
    )
}

private func statusTrampoline(ctx: UnsafeMutableRawPointer?, statusPtr: UnsafePointer<CChar>?) {
    guard let ctx, let statusPtr else { return }
    let bridge = Unmanaged<DingPinTransportBridge>.fromOpaque(ctx).takeUnretainedValue()
    bridge.onStatus?(String(cString: statusPtr))
}

private func probeTrampoline(ctx: UnsafeMutableRawPointer?, jsonPtr: UnsafePointer<CChar>?) {
    guard let ctx else { return }
    let box = Unmanaged<ProbeCallbackBox>.fromOpaque(ctx).takeRetainedValue()
    guard let jsonPtr,
          let data = String(cString: jsonPtr).data(using: .utf8),
          let results = try? JSONDecoder().decode([DeviceProbeResultModel].self, from: data)
    else {
        box.completion([])
        return
    }
    box.completion(results)
}

private func diagProgressTrampoline(ctx: UnsafeMutableRawPointer?, msgPtr: UnsafePointer<CChar>?) {
    guard let ctx, let msgPtr else { return }
    let bridge = Unmanaged<DingPinTransportBridge>.fromOpaque(ctx).takeUnretainedValue()
    bridge.onDiagProgress?(String(cString: msgPtr))
}

private func diagResultTrampoline(ctx: UnsafeMutableRawPointer?, jsonPtr: UnsafePointer<CChar>?) {
    guard let ctx, let jsonPtr else { return }
    let bridge = Unmanaged<DingPinTransportBridge>.fromOpaque(ctx).takeUnretainedValue()
    bridge.onDiagResult?(String(cString: jsonPtr))
}
