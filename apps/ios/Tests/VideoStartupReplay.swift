@main
enum VideoStartupReplay {
    static func main() {
        noPicturePacket()
        windowsFrameWithoutUsableFormat()
        sampleQueuedBeforePictureIsReady()
        switchAndReconnect()
        overloadedReceiver()
        var gate = MobileLayoutGate()
        func visible(_ width: Int, _ height: Int, at time: Int) -> Bool {
            gate.ready(width: width, height: height, canvasWidth: 400, canvasHeight: 800, elapsed: time)
        }
        precondition(!visible(1440, 900, at: 0) && !visible(1440, 900, at: 700))
        precondition(!visible(800, 1600, at: 800) && !visible(812, 1600, at: 950))
        precondition(visible(812, 1600, at: 1250))
        precondition(visible(1440, 900, at: 2400))
        RemoteViewportReplay.run()
        print("Video startup replay: 6 cases passed.")
    }

    private static func tick(_ milliseconds: UInt64) -> UInt64 { milliseconds * 1_000_000 }

    private static func overloadedReceiver() {
        var inbox = VideoBacklog<Int>(windowID: 9, selection: 1)
        precondition(!inbox.push(0, windowID: 3, key: true, at: 0))
        precondition(inbox.push(1, windowID: 9, key: true, at: 0))
        for i in 2...10 { precondition(!inbox.push(i, windowID: 9, key: false, at: tick(UInt64(i)))) }
        guard case .resync = inbox.take(selection: 1, at: tick(20)) else { preconditionFailure() }
        precondition(!inbox.push(11, windowID: 9, key: false, at: tick(21)))
        guard case .resync = inbox.take(selection: 1, at: tick(111)) else { preconditionFailure() }
        for attempt in 2...51 {
            let id = UInt64(attempt)
            inbox = VideoBacklog(windowID: 9, selection: id)
            precondition(inbox.push(1, windowID: 9, key: false, at: 0))
            precondition(!inbox.push(2, windowID: 9, key: true, at: tick(4)))
            guard case nil = inbox.take(selection: id - 1, at: tick(5)),
                  case .frame(2, 3) = inbox.take(selection: id, at: tick(7)),
                  case nil = inbox.take(selection: id, at: tick(8)) else { preconditionFailure() }
            precondition(inbox.push(3, windowID: 9, key: false, at: tick(10)))
        }
    }

    private static func noPicturePacket() {
        var trace = VideoStartupTrace()
        trace.reset(windowID: 10, at: tick(100))
        precondition(trace.lastStage == "waiting_for_packet")
        precondition(trace.needsEarlyProbe(generation: trace.generation))
        precondition(trace.shouldRetry(generation: trace.generation, observesDisplay: true))
        precondition(!trace.markReady(generation: trace.generation, at: tick(140)))
    }

    private static func windowsFrameWithoutUsableFormat() {
        var trace = VideoStartupTrace()
        trace.reset(windowID: 10, at: tick(100))
        precondition(trace.receive(windowID: 10, keyframe: true, at: tick(120)))
        // The media code could not create a format description. No sample was enqueued.
        trace.requireKeyframe()
        precondition(!trace.receive(windowID: 10, keyframe: false, at: tick(150)))
        precondition(trace.firstPacket == 20)
        precondition(!trace.needsEarlyProbe(generation: trace.generation))
        precondition(trace.firstSample == nil && trace.ready == nil)
        precondition(trace.lastStage == "packet_received")
        precondition(trace.receive(windowID: 10, keyframe: true, at: tick(550)))
        precondition(trace.enqueue(keyframe: true, at: tick(553)))
        precondition(trace.firstSample == 453)
    }

    private static func sampleQueuedBeforePictureIsReady() {
        var trace = VideoStartupTrace()
        trace.reset(windowID: 10, at: tick(100))
        precondition(trace.receive(windowID: 10, keyframe: true, at: tick(125)))
        precondition(trace.enqueue(keyframe: true, at: tick(127)))
        precondition(trace.lastStage == "sample_enqueued" && trace.ready == nil)
        precondition(trace.markReady(generation: trace.generation, at: tick(180)))
        precondition(trace.lastStage == "ready_for_display" && trace.ready == 80)
        precondition(!trace.markReady(generation: trace.generation, at: tick(210)))
        precondition(trace.ready == 80)
    }

    private static func switchAndReconnect() {
        var trace = VideoStartupTrace()
        trace.reset(windowID: 10, at: tick(100))
        let first = trace.generation
        precondition(trace.receive(windowID: 10, keyframe: true, at: tick(125)))
        precondition(trace.enqueue(keyframe: true, at: tick(127)))

        precondition(!trace.shouldRetry(generation: first, observesDisplay: false))
        trace.reset(windowID: 20, at: tick(130))
        precondition(!trace.shouldRetry(generation: first, observesDisplay: true))
        precondition(!trace.needsEarlyProbe(generation: first))
        precondition(!trace.receive(windowID: 10, keyframe: true, at: tick(131)))
        precondition(!trace.receive(windowID: 20, keyframe: false, at: tick(140)))
        precondition(trace.receive(windowID: 20, keyframe: true, at: tick(150)))
        precondition(trace.enqueue(keyframe: true, at: tick(152)))
        precondition(!trace.markReady(generation: first, at: tick(155)))
        let previous = trace.generation

        trace.reset(windowID: 0, at: tick(160))
        precondition(!trace.receive(windowID: 20, keyframe: true, at: tick(162)))
        trace.reset(windowID: 20, at: tick(190))
        precondition(trace.receive(windowID: 20, keyframe: true, at: tick(205)))
        precondition(trace.enqueue(keyframe: true, at: tick(208)))
        precondition(!trace.markReady(generation: previous, at: tick(210)))
        precondition(trace.markReady(generation: trace.generation, at: tick(219)))
        precondition(trace.firstPacket == 15 && trace.ready == 29)
        precondition(!trace.shouldRetry(generation: trace.generation, observesDisplay: true))
    }
}
