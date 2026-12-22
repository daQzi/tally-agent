enum RemoteVideoStage: String, Sendable {
    case waiting, decoding, adapting, ready, recovering, failed
    case inTransit = "in_transit"

    var labelKey: String { "ws.video_" + rawValue }
}

/// Tracks the first picture for one selected window. Callers serialize events on
/// the video queue and pass a monotonic clock so recorded sequences can be replayed.
struct VideoStartupTrace {
    private(set) var generation: UInt64 = 0
    private(set) var windowID: UInt32 = 0
    private(set) var needsKeyframe = true
    private(set) var firstPacket: UInt64?
    private(set) var firstSample: UInt64?
    private(set) var ready: UInt64?
    private var startedAt: UInt64 = 0

    mutating func reset(windowID: UInt32, at tick: UInt64) {
        generation &+= 1
        self.windowID = windowID
        startedAt = tick
        needsKeyframe = true
        firstPacket = nil
        firstSample = nil
        ready = nil
    }

    mutating func receive(windowID: UInt32, keyframe: Bool, at tick: UInt64) -> Bool {
        guard self.windowID != 0, windowID == self.windowID else { return false }
        if firstPacket == nil { firstPacket = elapsed(since: startedAt, at: tick) }
        return keyframe || !needsKeyframe
    }

    mutating func requireKeyframe() {
        needsKeyframe = true
    }

    @discardableResult
    mutating func enqueue(keyframe: Bool, at tick: UInt64) -> Bool {
        guard firstPacket != nil, keyframe || !needsKeyframe else { return false }
        if keyframe { needsKeyframe = false }
        guard firstSample == nil else { return false }
        firstSample = elapsed(since: startedAt, at: tick)
        return true
    }

    @discardableResult
    mutating func markReady(generation: UInt64, at tick: UInt64) -> Bool {
        guard generation == self.generation, firstSample != nil, ready == nil else { return false }
        ready = elapsed(since: startedAt, at: tick)
        return true
    }

    // A lost start request can leave a static window silent. A packet already in decoding
    // uses the normal decoder recovery path, not a second burst of keyframes.
    func needsEarlyProbe(generation: UInt64) -> Bool {
        generation == self.generation && windowID != 0 && firstPacket == nil
    }

    func shouldRetry(generation: UInt64, observesDisplay: Bool) -> Bool {
        self.generation == generation && windowID != 0 && ready == nil && (observesDisplay || firstSample == nil)
    }

    var lastStage: String {
        if ready != nil { return "ready_for_display" }
        if firstSample != nil { return "sample_enqueued" }
        if firstPacket != nil { return "packet_received" }
        return "waiting_for_packet"
    }

    private func elapsed(since start: UInt64, at tick: UInt64) -> UInt64 {
        (tick >= start ? tick - start : 0) / 1_000_000
    }
}

/// Called only after a picture exists. An app with a minimum width may never
/// reach the viewport ratio, so don't block access indefinitely.
struct MobileLayoutGate {
    private var width = 0, height = 0, changedAt = 0
    mutating func ready(width: Int, height: Int, canvasWidth: Float, canvasHeight: Float, elapsed: Int) -> Bool {
        if elapsed >= 2400 { return true }
        guard width > 0, height > 0, canvasWidth > 0, canvasHeight > 0 else { return false }
        if width != self.width || height != self.height {
            self.width = width; self.height = height; changedAt = elapsed
        }
        let relative = Float(width) * canvasHeight / (Float(height) * canvasWidth)
        return elapsed >= 350 && elapsed - changedAt >= 250 && (0.78...1.28).contains(relative)
    }
}
