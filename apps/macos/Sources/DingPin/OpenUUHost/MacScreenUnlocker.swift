import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// User-authorized macOS lock-screen remote unlocker.
/// Wakes the display and injects US ANSI hardware keycodes (including explicit Shift key events)
/// into the active lock-screen password prompt. Never logs or persists the password on disk,
/// enforces rate limiting, requires Accessibility, and diagnoses Secure Event Input blocks.
@MainActor
final class MacScreenUnlocker {
    struct UnlockOutcome: Sendable {
        let ok: Bool
        let reason: String
        let message: String
    }

    private var failedAttemptTimestamps: [Date] = []
    private var inFlight = false
    private let maxFailuresPerMinute = 3
    private let failureWindowSeconds: TimeInterval = 60

    func attemptUnlock(
        password: String,
        isScreenLocked: @escaping @MainActor () -> Bool,
        ensureDisplayAwake: @escaping @MainActor () async -> Bool
    ) async -> UnlockOutcome {
        guard !password.isEmpty else {
            return UnlockOutcome(ok: false, reason: "empty_password", message: "请输入电脑锁屏密码")
        }
        guard !inFlight else {
            return UnlockOutcome(ok: false, reason: "busy", message: "正在尝试解锁电脑，请稍候…")
        }

        let now = Date()
        failedAttemptTimestamps.removeAll { now.timeIntervalSince($0) > failureWindowSeconds }
        if failedAttemptTimestamps.count >= maxFailuresPerMinute {
            return UnlockOutcome(
                ok: false,
                reason: "rate_limited",
                message: "连续解锁失败次数过多，为保护电脑账号安全，请 60 秒后再试"
            )
        }

        if !isScreenLocked() {
            failedAttemptTimestamps.removeAll()
            return UnlockOutcome(ok: true, reason: "already_unlocked", message: "电脑已处于解锁状态")
        }

        // Prefer embedded root SMAppService.daemon when active — root HID injection bypasses
        // macOS Aqua user-space lock-screen isolation cleanly.
        let daemonStatus = PrivilegedUnlockService.shared.status
        let daemonReachable = await Task.detached(priority: .userInitiated) {
            PrivilegedUnlockService.shared.isSocketReachable
        }.value

        if !daemonReachable && !AXIsProcessTrusted() {
            return UnlockOutcome(
                ok: false,
                reason: "accessibility_required",
                message: "Mac 尚未授予「辅助功能」权限或启用「锁屏远程解锁服务」，请在 Tally 偏好设置中开启"
            )
        }

        inFlight = true
        defer { inFlight = false }

        // 1. Wake the display so macOS loginwindow lights up and activates the password field.
        //    NOTE: Never press Escape here — on macOS Sonoma/Sequoia/Tahoe lock screen,
        //    Escape immediately puts the display back to sleep!
        let woke = await ensureDisplayAwake()
        Self.spawnCaffeinateWake()
        try? await Task.sleep(for: .milliseconds(daemonReachable ? 350 : 700))

        let secureInputActive = IsSecureEventInputEnabled()
        OpenUULogger.shared.info(
            "UNLOCK",
            "attempting macOS lock-screen unlock woke=\(woke) daemon=\(daemonReachable) daemonStatus=\(daemonStatus.rawValue) secureInput=\(secureInputActive)"
        )

        // 2. Dispatch unlock keystrokes via root daemon when available, otherwise fall back to user-space.
        let pwdCopy = password
        let usedPrivilegedDaemon: Bool
        if daemonReachable {
            let reply = await Task.detached(priority: .userInitiated) {
                PrivilegedUnlockService.shared.sendUnlock(password: pwdCopy)
            }.value
            usedPrivilegedDaemon = reply?.ok == true
            if !usedPrivilegedDaemon && AXIsProcessTrusted() {
                await Task.detached(priority: .userInitiated) {
                    Self.typePasswordIntoLockScreen(pwdCopy)
                }.value
            }
        } else {
            usedPrivilegedDaemon = false
            await Task.detached(priority: .userInitiated) {
                Self.typePasswordIntoLockScreen(pwdCopy)
            }.value
        }

        // 3. Poll lock state up to 3.6 seconds to confirm unlock succeeded.
        for _ in 0..<24 {
            try? await Task.sleep(for: .milliseconds(150))
            if !isScreenLocked() {
                failedAttemptTimestamps.removeAll()
                OpenUULogger.shared.info("UNLOCK", "macOS screen unlocked cleanly via=\(usedPrivilegedDaemon ? "daemon" : "userspace")")
                return UnlockOutcome(ok: true, reason: "unlocked", message: "电脑已解锁，正在恢复画面…")
            }
        }

        let postSecureInput = IsSecureEventInputEnabled()
        OpenUULogger.shared.info(
            "UNLOCK",
            "macOS still locked after attempt via=\(usedPrivilegedDaemon ? "daemon" : "userspace") preSecure=\(secureInputActive) postSecure=\(postSecureInput)"
        )
        failedAttemptTimestamps.append(Date())

        if !usedPrivilegedDaemon {
            let daemonHint: String
            switch daemonStatus {
            case .requiresApproval:
                daemonHint = "锁屏远程解锁服务待批准，请在 Mac「系统设置 → 通用 → 登录项与扩展」中允许 Tally 后重试。"
            case .notInApplications:
                daemonHint = "将 Tally Agent.app 移入「应用程序」并在设置中开启「锁屏远程解锁服务」即可突破系统锁屏拦截。"
            case .disabled, .enabled:
                daemonHint = "请在 Mac 版 Tally 的「权限与设置」中开启「锁屏远程解锁服务」，或离席时改用「电脑防窥」。"
            }
            if secureInputActive || postSecureInput {
                return UnlockOutcome(
                    ok: false,
                    reason: "secure_input_blocked",
                    message: "macOS 锁屏安全输入已拦截普通按键；\(daemonHint)"
                )
            }
            return UnlockOutcome(
                ok: false,
                reason: "still_locked",
                message: "未能自动解锁：请核对电脑密码；若系统锁屏拦截按键，\(daemonHint)"
            )
        }
        return UnlockOutcome(
            ok: false,
            reason: "still_locked",
            message: "已通过锁屏解锁服务提交密码，但电脑仍处于锁屏状态，请核对 Mac 登录密码是否正确"
        )
    }

    func lockScreen() -> Bool {
        if PrivilegedUnlockService.shared.sendLock()?.ok == true {
            return true
        }
        guard AXIsProcessTrusted() else { return false }
        return Self.postLockScreenShortcut()
    }

    nonisolated static func postLockScreenShortcut() -> Bool {
        let src = CGEventSource(stateID: .hidSystemState)
        guard let qDown = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_Q), keyDown: true),
              let qUp = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_Q), keyDown: false) else {
            return false
        }
        qDown.flags = [.maskControl, .maskCommand]
        qUp.flags = [.maskControl, .maskCommand]
        qDown.post(tap: .cghidEventTap)
        usleep(25_000)
        qUp.post(tap: .cghidEventTap)
        return true
    }

    nonisolated private static func spawnCaffeinateWake() {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        proc.arguments = ["-u", "-t", "5"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
    }

    nonisolated static func typePasswordIntoLockScreen(_ password: String) {
        let src = CGEventSource(stateID: .hidSystemState)

        // 1. Gently nudge the cursor & tap Shift (non-printing) to wake the password field
        //    without putting the screen back to sleep (NEVER send Escape on macOS lock screen!).
        let center = CGPoint(x: 320, y: 240)
        CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: center, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        usleep(80_000)
        CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: center.x + 8, y: center.y + 4), mouseButton: .left)?
            .post(tap: .cghidEventTap)
        usleep(120_000)

        postRawKey(source: src, keyCode: CGKeyCode(kVK_Shift), keyDown: true, flags: .maskShift)
        usleep(25_000)
        postRawKey(source: src, keyCode: CGKeyCode(kVK_Shift), keyDown: false, flags: [])
        usleep(350_000)

        // 2. Clear any stale characters in the password prompt safely.
        postRawKey(source: src, keyCode: CGKeyCode(kVK_Command), keyDown: true, flags: .maskCommand)
        usleep(18_000)
        postKey(source: src, keyCode: CGKeyCode(kVK_ANSI_A), flags: .maskCommand)
        usleep(18_000)
        postRawKey(source: src, keyCode: CGKeyCode(kVK_Command), keyDown: false, flags: [])
        usleep(40_000)
        postKey(source: src, keyCode: CGKeyCode(kVK_Delete), flags: [])
        usleep(140_000)

        // 3. Type password using hardware US ANSI keycodes with explicit Shift keyDown/keyUp
        //    so loginwindow registers uppercase letters and shifted symbols reliably.
        for scalar in password.unicodeScalars {
            if let mapped = ansiKeyCode(for: scalar) {
                if mapped.shift {
                    postRawKey(source: src, keyCode: CGKeyCode(kVK_Shift), keyDown: true, flags: .maskShift)
                    usleep(18_000)
                    postKey(source: src, keyCode: mapped.keyCode, flags: .maskShift)
                    usleep(18_000)
                    postRawKey(source: src, keyCode: CGKeyCode(kVK_Shift), keyDown: false, flags: [])
                } else {
                    postKey(source: src, keyCode: mapped.keyCode, flags: [])
                }
            } else {
                var utf16 = Array(String(scalar).utf16)
                if let down = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: true),
                   let up = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: false) {
                    down.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: &utf16)
                    up.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: &utf16)
                    down.post(tap: .cghidEventTap)
                    usleep(18_000)
                    up.post(tap: .cghidEventTap)
                }
            }
            usleep(24_000)
        }

        usleep(120_000)
        postKey(source: src, keyCode: CGKeyCode(kVK_Return), flags: [])
    }

    nonisolated private static func postRawKey(
        source: CGEventSource?,
        keyCode: CGKeyCode,
        keyDown: Bool,
        flags: CGEventFlags
    ) {
        guard let ev = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: keyDown) else { return }
        ev.flags = flags
        ev.post(tap: .cghidEventTap)
    }

    nonisolated private static func postKey(source: CGEventSource?, keyCode: CGKeyCode, flags: CGEventFlags) {
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return
        }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        usleep(18_000)
        up.post(tap: .cghidEventTap)
    }

    nonisolated static func ansiKeyCode(for scalar: Unicode.Scalar) -> (keyCode: CGKeyCode, shift: Bool)? {
        switch scalar {
        case "a": return (CGKeyCode(kVK_ANSI_A), false)
        case "b": return (CGKeyCode(kVK_ANSI_B), false)
        case "c": return (CGKeyCode(kVK_ANSI_C), false)
        case "d": return (CGKeyCode(kVK_ANSI_D), false)
        case "e": return (CGKeyCode(kVK_ANSI_E), false)
        case "f": return (CGKeyCode(kVK_ANSI_F), false)
        case "g": return (CGKeyCode(kVK_ANSI_G), false)
        case "h": return (CGKeyCode(kVK_ANSI_H), false)
        case "i": return (CGKeyCode(kVK_ANSI_I), false)
        case "j": return (CGKeyCode(kVK_ANSI_J), false)
        case "k": return (CGKeyCode(kVK_ANSI_K), false)
        case "l": return (CGKeyCode(kVK_ANSI_L), false)
        case "m": return (CGKeyCode(kVK_ANSI_M), false)
        case "n": return (CGKeyCode(kVK_ANSI_N), false)
        case "o": return (CGKeyCode(kVK_ANSI_O), false)
        case "p": return (CGKeyCode(kVK_ANSI_P), false)
        case "q": return (CGKeyCode(kVK_ANSI_Q), false)
        case "r": return (CGKeyCode(kVK_ANSI_R), false)
        case "s": return (CGKeyCode(kVK_ANSI_S), false)
        case "t": return (CGKeyCode(kVK_ANSI_T), false)
        case "u": return (CGKeyCode(kVK_ANSI_U), false)
        case "v": return (CGKeyCode(kVK_ANSI_V), false)
        case "w": return (CGKeyCode(kVK_ANSI_W), false)
        case "x": return (CGKeyCode(kVK_ANSI_X), false)
        case "y": return (CGKeyCode(kVK_ANSI_Y), false)
        case "z": return (CGKeyCode(kVK_ANSI_Z), false)
        case "A": return (CGKeyCode(kVK_ANSI_A), true)
        case "B": return (CGKeyCode(kVK_ANSI_B), true)
        case "C": return (CGKeyCode(kVK_ANSI_C), true)
        case "D": return (CGKeyCode(kVK_ANSI_D), true)
        case "E": return (CGKeyCode(kVK_ANSI_E), true)
        case "F": return (CGKeyCode(kVK_ANSI_F), true)
        case "G": return (CGKeyCode(kVK_ANSI_G), true)
        case "H": return (CGKeyCode(kVK_ANSI_H), true)
        case "I": return (CGKeyCode(kVK_ANSI_I), true)
        case "J": return (CGKeyCode(kVK_ANSI_J), true)
        case "K": return (CGKeyCode(kVK_ANSI_K), true)
        case "L": return (CGKeyCode(kVK_ANSI_L), true)
        case "M": return (CGKeyCode(kVK_ANSI_M), true)
        case "N": return (CGKeyCode(kVK_ANSI_N), true)
        case "O": return (CGKeyCode(kVK_ANSI_O), true)
        case "P": return (CGKeyCode(kVK_ANSI_P), true)
        case "Q": return (CGKeyCode(kVK_ANSI_Q), true)
        case "R": return (CGKeyCode(kVK_ANSI_R), true)
        case "S": return (CGKeyCode(kVK_ANSI_S), true)
        case "T": return (CGKeyCode(kVK_ANSI_T), true)
        case "U": return (CGKeyCode(kVK_ANSI_U), true)
        case "V": return (CGKeyCode(kVK_ANSI_V), true)
        case "W": return (CGKeyCode(kVK_ANSI_W), true)
        case "X": return (CGKeyCode(kVK_ANSI_X), true)
        case "Y": return (CGKeyCode(kVK_ANSI_Y), true)
        case "Z": return (CGKeyCode(kVK_ANSI_Z), true)
        case "0": return (CGKeyCode(kVK_ANSI_0), false)
        case "1": return (CGKeyCode(kVK_ANSI_1), false)
        case "2": return (CGKeyCode(kVK_ANSI_2), false)
        case "3": return (CGKeyCode(kVK_ANSI_3), false)
        case "4": return (CGKeyCode(kVK_ANSI_4), false)
        case "5": return (CGKeyCode(kVK_ANSI_5), false)
        case "6": return (CGKeyCode(kVK_ANSI_6), false)
        case "7": return (CGKeyCode(kVK_ANSI_7), false)
        case "8": return (CGKeyCode(kVK_ANSI_8), false)
        case "9": return (CGKeyCode(kVK_ANSI_9), false)
        case ")": return (CGKeyCode(kVK_ANSI_0), true)
        case "!": return (CGKeyCode(kVK_ANSI_1), true)
        case "@": return (CGKeyCode(kVK_ANSI_2), true)
        case "#": return (CGKeyCode(kVK_ANSI_3), true)
        case "$": return (CGKeyCode(kVK_ANSI_4), true)
        case "%": return (CGKeyCode(kVK_ANSI_5), true)
        case "^": return (CGKeyCode(kVK_ANSI_6), true)
        case "&": return (CGKeyCode(kVK_ANSI_7), true)
        case "*": return (CGKeyCode(kVK_ANSI_8), true)
        case "(": return (CGKeyCode(kVK_ANSI_9), true)
        case " ": return (CGKeyCode(kVK_Space), false)
        case "-": return (CGKeyCode(kVK_ANSI_Minus), false)
        case "_": return (CGKeyCode(kVK_ANSI_Minus), true)
        case "=": return (CGKeyCode(kVK_ANSI_Equal), false)
        case "+": return (CGKeyCode(kVK_ANSI_Equal), true)
        case "[": return (CGKeyCode(kVK_ANSI_LeftBracket), false)
        case "{": return (CGKeyCode(kVK_ANSI_LeftBracket), true)
        case "]": return (CGKeyCode(kVK_ANSI_RightBracket), false)
        case "}": return (CGKeyCode(kVK_ANSI_RightBracket), true)
        case "\\": return (CGKeyCode(kVK_ANSI_Backslash), false)
        case "|": return (CGKeyCode(kVK_ANSI_Backslash), true)
        case ";": return (CGKeyCode(kVK_ANSI_Semicolon), false)
        case ":": return (CGKeyCode(kVK_ANSI_Semicolon), true)
        case "'": return (CGKeyCode(kVK_ANSI_Quote), false)
        case "\"": return (CGKeyCode(kVK_ANSI_Quote), true)
        case ",": return (CGKeyCode(kVK_ANSI_Comma), false)
        case "<": return (CGKeyCode(kVK_ANSI_Comma), true)
        case ".": return (CGKeyCode(kVK_ANSI_Period), false)
        case ">": return (CGKeyCode(kVK_ANSI_Period), true)
        case "/": return (CGKeyCode(kVK_ANSI_Slash), false)
        case "?": return (CGKeyCode(kVK_ANSI_Slash), true)
        case "`": return (CGKeyCode(kVK_ANSI_Grave), false)
        case "~": return (CGKeyCode(kVK_ANSI_Grave), true)
        default: return nil
        }
    }
}
