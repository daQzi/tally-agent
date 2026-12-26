import DingPinCore
import Foundation
import SwiftUI

/// Explicit entrypoint allowing the same signed `Tally` executable to run either as
/// the normal menu-bar UI app or as the headless `SMAppService.daemon` lock-screen unlock helper
/// (`Contents/MacOS/Tally --unlock-daemon`) without initializing AppKit / MenuBarExtra.
@main
enum TallyEntrypoint {
    static func main() {
        if CommandLine.arguments.contains(PrivilegedUnlockProtocol.daemonArgument) {
            PrivilegedUnlockDaemon.run()
        } else {
            DingPinApp.main()
        }
    }
}
