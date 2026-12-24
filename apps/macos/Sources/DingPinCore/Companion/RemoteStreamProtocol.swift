import CryptoKit
import Foundation

// MARK: - Media Socket Binary Framing (18-byte Big-Endian Header)

public enum RemoteMediaFrameType: UInt8, Codable, Sendable, CaseIterable {
    case spsPps = 0x01
    case idrKeyframe = 0x02
    case pFrame = 0x03
    case audioAAC = 0x04
    case cursorUpdate = 0x05
}

public struct RemoteMediaFrameFlags: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let keyframe = RemoteMediaFrameFlags(rawValue: 1 << 0)
    public static let portraitStage = RemoteMediaFrameFlags(rawValue: 1 << 1)
}

/// Cross-platform 18-byte Big-Endian framing header shared by macOS Host and Android/iOS native clients:
/// `[1B type][1B flags][4B seq][8B ptsUs][4B payloadLength]`.
public struct RemoteMediaFrameHeader: Sendable, Equatable {
    public static let byteSize = 18
    public static let maxPayloadBytes = 8 * 1024 * 1024

    public let type: RemoteMediaFrameType
    public let flags: RemoteMediaFrameFlags
    public let seq: UInt32
    public let ptsUs: UInt64
    public let payloadLength: UInt32

    public init(
        type: RemoteMediaFrameType,
        flags: RemoteMediaFrameFlags = [],
        seq: UInt32,
        ptsUs: UInt64,
        payloadLength: UInt32
    ) {
        self.type = type
        self.flags = flags
        self.seq = seq
        self.ptsUs = ptsUs
        self.payloadLength = payloadLength
    }

    public func encode() -> Data {
        var out = Data(capacity: Self.byteSize)
        out.append(type.rawValue)
        out.append(flags.rawValue)
        appendBigEndian(seq, to: &out)
        appendBigEndian(ptsUs, to: &out)
        appendBigEndian(payloadLength, to: &out)
        return out
    }

    public static func decode(from data: Data) -> RemoteMediaFrameHeader? {
        guard data.count >= byteSize else { return nil }
        let start = data.startIndex
        guard let frameType = RemoteMediaFrameType(rawValue: data[start]) else {
            return nil
        }
        let flags = RemoteMediaFrameFlags(rawValue: data[data.index(start, offsetBy: 1)])
        let seq = readUInt32BE(data, offset: 2)
        let ptsUs = readUInt64BE(data, offset: 6)
        let payloadLength = readUInt32BE(data, offset: 14)
        return RemoteMediaFrameHeader(
            type: frameType,
            flags: flags,
            seq: seq,
            ptsUs: ptsUs,
            payloadLength: payloadLength
        )
    }

    public static func pack(header: RemoteMediaFrameHeader, payload: Data) -> Data {
        var packet = Data(capacity: byteSize + payload.count)
        packet.append(header.encode())
        packet.append(payload)
        return packet
    }

    public static func pack(
        type: RemoteMediaFrameType,
        flags: RemoteMediaFrameFlags = [],
        seq: UInt32,
        ptsUs: UInt64,
        payload: Data
    ) -> Data {
        let header = RemoteMediaFrameHeader(
            type: type,
            flags: flags,
            seq: seq,
            ptsUs: ptsUs,
            payloadLength: UInt32(clamping: payload.count)
        )
        return pack(header: header, payload: payload)
    }

    private func appendBigEndian<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func readUInt32BE(_ data: Data, offset: Int) -> UInt32 {
        let b0 = UInt32(data[data.index(data.startIndex, offsetBy: offset)])
        let b1 = UInt32(data[data.index(data.startIndex, offsetBy: offset + 1)])
        let b2 = UInt32(data[data.index(data.startIndex, offsetBy: offset + 2)])
        let b3 = UInt32(data[data.index(data.startIndex, offsetBy: offset + 3)])
        return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
    }

    private static func readUInt64BE(_ data: Data, offset: Int) -> UInt64 {
        var value: UInt64 = 0
        for i in 0..<8 {
            value = (value << 8) | UInt64(data[data.index(data.startIndex, offsetBy: offset + i)])
        }
        return value
    }
}

public enum RemoteFrameDecodeError: Error, Sendable, Equatable {
    case invalidHeader
    case payloadTooLarge(UInt32)
}

/// Stateful streaming decoder slicing arbitrary TCP chunks into complete Media frames.
public struct RemoteMediaFrameDecoder: Sendable {
    private var buffer = Data()

    public init() {}

    public mutating func append(_ chunk: Data) throws -> [(header: RemoteMediaFrameHeader, payload: Data)] {
        if !chunk.isEmpty {
            buffer.append(chunk)
        }
        var frames: [(header: RemoteMediaFrameHeader, payload: Data)] = []

        while buffer.count >= RemoteMediaFrameHeader.byteSize {
            guard let header = RemoteMediaFrameHeader.decode(from: buffer) else {
                buffer.removeAll(keepingCapacity: false)
                throw RemoteFrameDecodeError.invalidHeader
            }
            guard header.payloadLength <= UInt32(RemoteMediaFrameHeader.maxPayloadBytes) else {
                buffer.removeAll(keepingCapacity: false)
                throw RemoteFrameDecodeError.payloadTooLarge(header.payloadLength)
            }
            let totalNeeded = RemoteMediaFrameHeader.byteSize + Int(header.payloadLength)
            guard buffer.count >= totalNeeded else {
                break
            }
            let payloadStart = buffer.index(buffer.startIndex, offsetBy: RemoteMediaFrameHeader.byteSize)
            let payloadEnd = buffer.index(buffer.startIndex, offsetBy: totalNeeded)
            let payload = Data(buffer[payloadStart..<payloadEnd])
            buffer.removeSubrange(buffer.startIndex..<payloadEnd)
            frames.append((header, payload))
        }

        return frames
    }
}

// MARK: - Control Socket Length-Prefixed JSON Framing (4-byte Big-Endian Length)

public enum RemoteControlFrameCodec {
    public static let maxFrameBytes = 2 * 1024 * 1024

    public static func encodePayload(_ payload: Data) -> Data {
        var packet = Data(capacity: 4 + payload.count)
        var be = UInt32(clamping: payload.count).bigEndian
        withUnsafeBytes(of: &be) { packet.append(contentsOf: $0) }
        packet.append(payload)
        return packet
    }

    public static func encodeJSON<T: Encodable>(_ value: T, encoder: JSONEncoder = JSONEncoder()) throws -> Data {
        let jsonData = try encoder.encode(value)
        return encodePayload(jsonData)
    }
}

public struct RemoteControlFrameDecoder: Sendable {
    private var buffer = Data()

    public init() {}

    public var bufferedRemainingData: Data { buffer }

    public mutating func append(_ chunk: Data) throws -> [Data] {
        if !chunk.isEmpty {
            buffer.append(chunk)
        }
        var payloads: [Data] = []

        while buffer.count >= 4 {
            let s = buffer.startIndex
            let length = (UInt32(buffer[s]) << 24)
                | (UInt32(buffer[buffer.index(s, offsetBy: 1)]) << 16)
                | (UInt32(buffer[buffer.index(s, offsetBy: 2)]) << 8)
                | UInt32(buffer[buffer.index(s, offsetBy: 3)])

            guard length <= UInt32(RemoteControlFrameCodec.maxFrameBytes) else {
                buffer.removeAll(keepingCapacity: false)
                throw RemoteFrameDecodeError.payloadTooLarge(length)
            }
            let totalNeeded = 4 + Int(length)
            guard buffer.count >= totalNeeded else {
                break
            }
            let payloadStart = buffer.index(s, offsetBy: 4)
            let payloadEnd = buffer.index(s, offsetBy: totalNeeded)
            payloads.append(Data(buffer[payloadStart..<payloadEnd]))
            buffer.removeSubrange(s..<payloadEnd)
        }

        return payloads
    }
}

// MARK: - Cross-Platform JSON Control Protocol Models

public struct RemoteConnectionHello: Codable, Sendable, Equatable {
    public let role: String
    public let token: String
    public let deviceName: String?
    public let viewportWidth: Double?
    public let viewportHeight: Double?
    public let pinId: String?
    public let protocolVersion: Int

    public init(
        role: String,
        token: String,
        deviceName: String? = nil,
        viewportWidth: Double? = nil,
        viewportHeight: Double? = nil,
        pinId: String? = nil,
        protocolVersion: Int = 1
    ) {
        self.role = role
        self.token = token
        self.deviceName = deviceName
        self.viewportWidth = viewportWidth
        self.viewportHeight = viewportHeight
        self.pinId = pinId
        self.protocolVersion = protocolVersion
    }
}

public struct RemoteControlClientMessage: Codable, Sendable, Equatable {
    public let type: String
    public let pinId: String?
    public let nx: Double?
    public let ny: Double?
    public let dx: Double?
    public let dy: Double?
    public let relative: Bool?
    public let button: CompanionMouseButton?
    public let clickCount: Int?
    public let modifiers: CompanionKeyModifiers?
    public let deltaX: Double?
    public let deltaY: Double?
    public let isPinchZoom: Bool?
    public let keyCode: UInt16?
    public let text: String?
    public let submitMode: String?
    public let actionKind: CompanionPresetKind?
    public let actionPayload: String?
    public let pressReturn: Bool?
    public let challengeId: String?
    public let goal: String?
    public let bypassSafety: Bool?
    public let stageMode: String?
    public let viewportWidth: Double?
    public let viewportHeight: Double?
    public let orientation: String?
    public let enabled: Bool?
    public let lockOnExit: Bool?
    public let clientTimeMs: UInt64?
    public let windowId: UInt32?
    public let bundleId: String?

    public init(
        type: String,
        pinId: String? = nil,
        nx: Double? = nil,
        ny: Double? = nil,
        dx: Double? = nil,
        dy: Double? = nil,
        relative: Bool? = nil,
        button: CompanionMouseButton? = nil,
        clickCount: Int? = nil,
        modifiers: CompanionKeyModifiers? = nil,
        deltaX: Double? = nil,
        deltaY: Double? = nil,
        isPinchZoom: Bool? = nil,
        keyCode: UInt16? = nil,
        text: String? = nil,
        submitMode: String? = nil,
        actionKind: CompanionPresetKind? = nil,
        actionPayload: String? = nil,
        pressReturn: Bool? = nil,
        challengeId: String? = nil,
        goal: String? = nil,
        bypassSafety: Bool? = nil,
        stageMode: String? = nil,
        viewportWidth: Double? = nil,
        viewportHeight: Double? = nil,
        orientation: String? = nil,
        enabled: Bool? = nil,
        lockOnExit: Bool? = nil,
        clientTimeMs: UInt64? = nil,
        windowId: UInt32? = nil,
        bundleId: String? = nil
    ) {
        self.type = type
        self.pinId = pinId
        self.nx = nx
        self.ny = ny
        self.dx = dx
        self.dy = dy
        self.relative = relative
        self.button = button
        self.clickCount = clickCount
        self.modifiers = modifiers
        self.deltaX = deltaX
        self.deltaY = deltaY
        self.isPinchZoom = isPinchZoom
        self.keyCode = keyCode
        self.text = text
        self.submitMode = submitMode
        self.actionKind = actionKind
        self.actionPayload = actionPayload
        self.pressReturn = pressReturn
        self.challengeId = challengeId
        self.goal = goal
        self.bypassSafety = bypassSafety
        self.stageMode = stageMode
        self.viewportWidth = viewportWidth
        self.viewportHeight = viewportHeight
        self.orientation = orientation
        self.enabled = enabled
        self.lockOnExit = lockOnExit
        self.clientTimeMs = clientTimeMs
        self.windowId = windowId
        self.bundleId = bundleId
    }
}

public struct RemotePinThumbnail: Codable, Sendable, Equatable {
    public let pinId: String
    public let imageBase64: String
    public let width: Int
    public let height: Int
    public let updatedAtMs: UInt64

    public init(
        pinId: String,
        imageBase64: String,
        width: Int,
        height: Int,
        updatedAtMs: UInt64
    ) {
        self.pinId = pinId
        self.imageBase64 = imageBase64
        self.width = width
        self.height = height
        self.updatedAtMs = updatedAtMs
    }
}

public struct RemoteRunningAppItem: Codable, Sendable, Equatable {
    public let windowId: UInt32
    public let bundleId: String
    public let appName: String
    public let windowTitle: String
    public let windowCount: Int
    public let iconBase64: String?

    public init(
        windowId: UInt32,
        bundleId: String,
        appName: String,
        windowTitle: String,
        windowCount: Int,
        iconBase64: String? = nil
    ) {
        self.windowId = windowId
        self.bundleId = bundleId
        self.appName = appName
        self.windowTitle = windowTitle
        self.windowCount = windowCount
        self.iconBase64 = iconBase64
    }
}

public struct RemoteWatchAlertPush: Codable, Sendable, Equatable {
    public let alertId: String
    public let pinId: String
    public let appName: String
    public let bundleId: String
    public let headline: String
    public let summary: String
    public let severity: String
    public let timestampMs: UInt64
    public let thumbnailBase64: String?
    public let deviceCode: String?
    public let agentKind: String?
    public let deepLink: String?

    public init(
        alertId: String,
        pinId: String,
        appName: String,
        bundleId: String,
        headline: String,
        summary: String,
        severity: String,
        timestampMs: UInt64,
        thumbnailBase64: String? = nil,
        deviceCode: String? = nil,
        agentKind: String? = nil,
        deepLink: String? = nil
    ) {
        self.alertId = alertId
        self.pinId = pinId
        self.appName = appName
        self.bundleId = bundleId
        self.headline = headline
        self.summary = summary
        self.severity = severity
        self.timestampMs = timestampMs
        self.thumbnailBase64 = thumbnailBase64
        self.deviceCode = deviceCode
        self.agentKind = agentKind
        self.deepLink = deepLink
    }
}

public struct RemoteListenTranscriptItem: Codable, Sendable, Equatable {
    public let id: String
    public let speaker: String
    public let text: String
    public let isFinal: Bool
    public let elapsedSeconds: Double

    public init(
        id: String,
        speaker: String,
        text: String,
        isFinal: Bool,
        elapsedSeconds: Double
    ) {
        self.id = id
        self.speaker = speaker
        self.text = text
        self.isFinal = isFinal
        self.elapsedSeconds = elapsedSeconds
    }
}

public struct RemoteListenCardItem: Codable, Sendable, Equatable {
    public let id: String
    public let questionSummary: String
    public let markdownAnswer: String
    public let providerLabel: String
    public let isStreaming: Bool

    public init(
        id: String,
        questionSummary: String,
        markdownAnswer: String,
        providerLabel: String,
        isStreaming: Bool
    ) {
        self.id = id
        self.questionSummary = questionSummary
        self.markdownAnswer = markdownAnswer
        self.providerLabel = providerLabel
        self.isStreaming = isStreaming
    }
}

public struct RemoteListenSessionSummary: Codable, Sendable, Equatable {
    public let pinId: String
    public let isStandalone: Bool
    public let appName: String
    public let title: String
    public let isListening: Bool
    public let elapsedClockText: String
    public let statusBanner: String
    public let entries: [RemoteListenTranscriptItem]
    public let activeWindowPartial: String?
    public let activeMicPartial: String?
    public let cards: [RemoteListenCardItem]

    public init(
        pinId: String,
        isStandalone: Bool,
        appName: String,
        title: String,
        isListening: Bool,
        elapsedClockText: String,
        statusBanner: String,
        entries: [RemoteListenTranscriptItem] = [],
        activeWindowPartial: String? = nil,
        activeMicPartial: String? = nil,
        cards: [RemoteListenCardItem] = []
    ) {
        self.pinId = pinId
        self.isStandalone = isStandalone
        self.appName = appName
        self.title = title
        self.isListening = isListening
        self.elapsedClockText = elapsedClockText
        self.statusBanner = statusBanner
        self.entries = entries
        self.activeWindowPartial = activeWindowPartial
        self.activeMicPartial = activeMicPartial
        self.cards = cards
    }
}

public struct RemoteControlServerMessage: Codable, Sendable, Equatable {
    public let type: String
    public let ok: Bool?
    public let message: String?
    public let code: String?
    public let sessionId: String?
    public let protocolVersion: Int?
    public let allowControl: Bool?
    public let serverCapabilities: [String]?
    public let apkDownloadUrl: String?
    public let pins: [CompanionPinSummary]?
    public let pinId: String?
    public let activePinId: String?
    public let width: Int?
    public let height: Int?
    public let bundleId: String?
    public let appName: String?
    public let recommendedGesturePreset: CompanionGesturePreset?
    public let splitPaneRatio: Double?
    public let shouldAutoStage: Bool?
    public let stageActive: Bool?
    public let stageMode: String?
    public let actualWidth: Double?
    public let actualHeight: Double?
    public let stageSupported: Bool?
    public let privacyEnabled: Bool?
    public let lockOnExit: Bool?
    public let blockedHighRisk: Bool?
    public let challengeId: String?
    public let matchedRules: [String]?
    public let driftedAppName: String?
    public let driftedBundleId: String?
    public let cursorShape: String?
    public let nx: Double?
    public let ny: Double?
    public let text: String?
    public let clientTimeMs: UInt64?
    public let serverTimeMs: UInt64?
    public let thumbnails: [RemotePinThumbnail]?
    public let runningApps: [RemoteRunningAppItem]?
    public let watchAlert: RemoteWatchAlertPush?
    public let listenSessions: [RemoteListenSessionSummary]?
    public let activeListenPinId: String?

    public init(
        type: String,
        ok: Bool? = nil,
        message: String? = nil,
        code: String? = nil,
        sessionId: String? = nil,
        protocolVersion: Int? = nil,
        allowControl: Bool? = nil,
        serverCapabilities: [String]? = nil,
        apkDownloadUrl: String? = nil,
        pins: [CompanionPinSummary]? = nil,
        pinId: String? = nil,
        activePinId: String? = nil,
        width: Int? = nil,
        height: Int? = nil,
        bundleId: String? = nil,
        appName: String? = nil,
        recommendedGesturePreset: CompanionGesturePreset? = nil,
        splitPaneRatio: Double? = nil,
        shouldAutoStage: Bool? = nil,
        stageActive: Bool? = nil,
        stageMode: String? = nil,
        actualWidth: Double? = nil,
        actualHeight: Double? = nil,
        stageSupported: Bool? = nil,
        privacyEnabled: Bool? = nil,
        lockOnExit: Bool? = nil,
        blockedHighRisk: Bool? = nil,
        challengeId: String? = nil,
        matchedRules: [String]? = nil,
        driftedAppName: String? = nil,
        driftedBundleId: String? = nil,
        cursorShape: String? = nil,
        nx: Double? = nil,
        ny: Double? = nil,
        text: String? = nil,
        clientTimeMs: UInt64? = nil,
        serverTimeMs: UInt64? = nil,
        thumbnails: [RemotePinThumbnail]? = nil,
        runningApps: [RemoteRunningAppItem]? = nil,
        watchAlert: RemoteWatchAlertPush? = nil,
        listenSessions: [RemoteListenSessionSummary]? = nil,
        activeListenPinId: String? = nil
    ) {
        self.type = type
        self.ok = ok
        self.message = message
        self.code = code
        self.sessionId = sessionId
        self.protocolVersion = protocolVersion
        self.allowControl = allowControl
        self.serverCapabilities = serverCapabilities
        self.apkDownloadUrl = apkDownloadUrl
        self.pins = pins
        self.pinId = pinId
        self.activePinId = activePinId
        self.width = width
        self.height = height
        self.bundleId = bundleId
        self.appName = appName
        self.recommendedGesturePreset = recommendedGesturePreset
        self.splitPaneRatio = splitPaneRatio
        self.shouldAutoStage = shouldAutoStage
        self.stageActive = stageActive
        self.stageMode = stageMode
        self.actualWidth = actualWidth
        self.actualHeight = actualHeight
        self.stageSupported = stageSupported
        self.privacyEnabled = privacyEnabled
        self.lockOnExit = lockOnExit
        self.blockedHighRisk = blockedHighRisk
        self.challengeId = challengeId
        self.matchedRules = matchedRules
        self.driftedAppName = driftedAppName
        self.driftedBundleId = driftedBundleId
        self.cursorShape = cursorShape
        self.nx = nx
        self.ny = ny
        self.text = text
        self.clientTimeMs = clientTimeMs
        self.serverTimeMs = serverTimeMs
        self.thumbnails = thumbnails
        self.runningApps = runningApps
        self.watchAlert = watchAlert
        self.listenSessions = listenSessions
        self.activeListenPinId = activeListenPinId
    }
}

public struct RemoteCursorPayload: Codable, Sendable, Equatable {
    public let shape: String
    public let nx: Double
    public let ny: Double

    public init(shape: String, nx: Double, ny: Double) {
        self.shape = shape
        self.nx = nx
        self.ny = ny
    }
}

// MARK: - TOFU Pairing URI & Single-App Mobile Adaptation Hints

public struct RemotePairURI: Sendable, Equatable {
    public let lanHost: String?
    public let tailscaleHost: String?
    public let tlsPort: UInt16
    public let webPort: UInt16
    public let fingerprintSHA256: String
    public let token: String
    public let version: Int

    public init(
        lanHost: String?,
        tailscaleHost: String?,
        tlsPort: UInt16,
        webPort: UInt16,
        fingerprintSHA256: String,
        token: String,
        version: Int = 1
    ) {
        self.lanHost = lanHost
        self.tailscaleHost = tailscaleHost
        self.tlsPort = tlsPort
        self.webPort = webPort
        self.fingerprintSHA256 = fingerprintSHA256.lowercased()
        self.token = token
        self.version = version
    }

    public func build() -> String {
        var components = URLComponents()
        components.scheme = "tally"
        components.host = "pair"
        var items: [URLQueryItem] = []
        if let lanHost, !lanHost.isEmpty {
            items.append(URLQueryItem(name: "host", value: lanHost))
        }
        if let tailscaleHost, !tailscaleHost.isEmpty {
            items.append(URLQueryItem(name: "ts", value: tailscaleHost))
        }
        items.append(URLQueryItem(name: "port", value: String(tlsPort)))
        if webPort > 0 {
            items.append(URLQueryItem(name: "webPort", value: String(webPort)))
        }
        items.append(URLQueryItem(name: "fp", value: fingerprintSHA256))
        items.append(URLQueryItem(name: "token", value: token))
        items.append(URLQueryItem(name: "v", value: String(version)))
        components.queryItems = items
        return components.string ?? "tally://pair?port=\(tlsPort)&fp=\(fingerprintSHA256)&token=\(token)&v=\(version)"
    }

    public static func parse(_ raw: String) -> RemotePairURI? {
        guard let components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(),
              (scheme == "tally" || scheme == "dingpin"),
              components.host?.lowercased() == "pair",
              let items = components.queryItems
        else {
            return nil
        }

        let map = Dictionary(items.compactMap { item -> (String, String)? in
            guard let val = item.value else { return nil }
            return (item.name, val)
        }, uniquingKeysWith: { first, _ in first })

        guard let portStr = map["port"],
              let tlsPort = UInt16(portStr),
              tlsPort > 0,
              let fp = map["fp"], !fp.isEmpty,
              let token = map["token"], !token.isEmpty
        else {
            return nil
        }

        let webPort = map["webPort"].flatMap(UInt16.init) ?? 0
        let version = map["v"].flatMap(Int.init) ?? 1

        return RemotePairURI(
            lanHost: map["host"],
            tailscaleHost: map["ts"],
            tlsPort: tlsPort,
            webPort: webPort,
            fingerprintSHA256: fp,
            token: token,
            version: version
        )
    }

    public static func apkDownloadURL(host: String, httpPort: UInt16) -> String {
        "http://\(host):\(httpPort)/download/dingpin-android.apk"
    }

    public static func sha256Hex(of derCertificateData: Data) -> String {
        let digest = SHA256.hash(data: derCertificateData)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

public struct RemoteAppAdaptationHint: Sendable, Equatable {
    public let recommendedGesturePreset: CompanionGesturePreset
    public let splitPaneRatio: Double?
    public let preferredOrientation: String

    public init(
        recommendedGesturePreset: CompanionGesturePreset,
        splitPaneRatio: Double?,
        preferredOrientation: String
    ) {
        self.recommendedGesturePreset = recommendedGesturePreset
        self.splitPaneRatio = splitPaneRatio
        self.preferredOrientation = preferredOrientation
    }

    public static func defaultHint(bundleID: String, appName: String) -> RemoteAppAdaptationHint {
        let rec = AppMobileAdaptationEngine.recommend(bundleID: bundleID, appName: appName)
        return RemoteAppAdaptationHint(
            recommendedGesturePreset: rec.recommendedGesturePreset,
            splitPaneRatio: rec.splitPaneRatio,
            preferredOrientation: rec.preferredOrientation
        )
    }
}
