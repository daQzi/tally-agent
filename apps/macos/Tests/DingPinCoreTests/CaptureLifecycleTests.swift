import CoreGraphics
import DingPinCore
import Testing

@Suite("5-State Capture Resilience & Restart Reconnect Matcher")
struct CaptureLifecycleTests {
    @Test("The app picker preserves the first eligible window and keeps unrelated processes apart")
    func applicationPicker() {
        func window(_ id: UInt32, pid: Int32, bundle: String) -> WindowIdentity {
            WindowIdentity(windowID: id, processID: pid, bundleID: bundle, appName: "Work",
                           title: "Project", frame: .zero, isOnScreen: true)
        }
        let windows = [window(6, pid: 8, bundle: "com.example.work"), window(2, pid: 9, bundle: "com.example.Work"),
                       window(3, pid: 10, bundle: ""), window(4, pid: 11, bundle: ""), window(5, pid: 10, bundle: "")]
        #expect(windows.applicationRepresentatives.map(\.id) == [6, 3, 4])
    }

    @Test("Walks through all 5 states and exhausts reconnects at 3 attempts")
    func fiveStateLifecycleMachine() {
        var machine = CaptureLifecycleMachine(maxReconnectAttempts: 3)
        #expect(machine.state == .initializing)

        // Minimized or covered initially
        _ = machine.handle(.frameBlankOrSuspended)
        #expect(machine.state == .waitingForVisibility)

        // Becomes visible -> streaming
        _ = machine.handle(.frameComplete(fps: 30))
        #expect(machine.state == .streaming(fps: 30))

        // Transient errors schedule up to 3 reconnects with exponential backoff
        let a1 = machine.handle(.streamError("display sleep"))
        #expect(a1 == .scheduleReconnect(attempt: 1, delaySeconds: 0.6))
        #expect(machine.state == .reconnecting(attempt: 1, maxAttempts: 3))

        let a2 = machine.handle(.streamError("timeout"))
        #expect(a2 == .scheduleReconnect(attempt: 2, delaySeconds: 1.5))
        #expect(machine.state == .reconnecting(attempt: 2, maxAttempts: 3))

        let a3 = machine.handle(.streamError("timeout"))
        #expect(a3 == .scheduleReconnect(attempt: 3, delaySeconds: 3.0))
        #expect(machine.state == .reconnecting(attempt: 3, maxAttempts: 3))

        // 4th consecutive failure transitions cleanly to sourceLost
        let a4 = machine.handle(.streamError("still dead"))
        #expect(a4 == .teardownStream(reason: .reconnectExhausted))
        #expect(machine.state == .sourceLost(reason: .reconnectExhausted))
    }

    @Test("Handles sleep/wake and permanent window closure safely")
    func sleepWakeAndWindowClose() {
        var machine = CaptureLifecycleMachine(maxReconnectAttempts: 3)
        _ = machine.handle(.frameComplete(fps: 5))
        #expect(machine.handle(.systemSleep) == .pauseStream)
        #expect(machine.handle(.systemWake) == .resumeOrReconnect)
        #expect(machine.state == .reconnecting(attempt: 1, maxAttempts: 3))

        _ = machine.handle(.reconnectSucceeded(fps: 30))
        #expect(machine.state == .streaming(fps: 30))

        let closeAction = machine.handle(.sourceClosed)
        #expect(closeAction == .teardownStream(reason: .windowClosed))
        #expect(machine.state == .sourceLost(reason: .windowClosed))
    }

    @Test("Reconnect matcher handles exact ID, title, fuzzy terminal titles, and rejects other apps")
    func windowReconnectTiers() {
        let target = PinSourceSpec(
            kind: .windowRegion,
            windowID: 101,
            displayID: nil,
            bundleID: "com.googlecode.iterm2",
            appName: "iTerm2",
            windowTitle: "dingpin — claude code build"
        )

        let otherApp = WindowIdentity(
            windowID: 101,
            processID: 20,
            bundleID: "com.apple.Safari",
            appName: "Safari",
            title: "dingpin — claude code build",
            frame: CGRect(x: 0, y: 0, width: 900, height: 700),
            isOnScreen: true
        )
        // Must NEVER match a different bundleID even if windowID collided across restarts
        #expect(WindowReconnectMatcher.findBestMatch(target: target, candidates: [otherApp]) == nil)

        let fuzzyTerminal = WindowIdentity(
            windowID: 555,
            processID: 44,
            bundleID: "com.googlecode.iterm2",
            appName: "iTerm2",
            title: "dingpin — claude code test (running)",
            frame: CGRect(x: 0, y: 0, width: 900, height: 700),
            isOnScreen: true
        )
        let distraction = WindowIdentity(
            windowID: 556,
            processID: 44,
            bundleID: "com.googlecode.iterm2",
            appName: "iTerm2",
            title: "htop system monitor",
            frame: CGRect(x: 0, y: 0, width: 900, height: 700),
            isOnScreen: true
        )

        let matched = WindowReconnectMatcher.findBestMatch(target: target, candidates: [otherApp, distraction, fuzzyTerminal])
        #expect(matched?.windowID == 555)
    }
}
