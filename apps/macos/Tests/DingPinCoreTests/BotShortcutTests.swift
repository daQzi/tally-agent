import Testing
import Foundation
@testable import DingPinCore

@Suite("Quick launch grants")
struct BotShortcutTests {
    let launch = Date(timeIntervalSince1970: 1700000000)
    func window(_ number: UInt32, _ bundle: String = "codex") -> WindowIdentity {
        WindowIdentity(windowID: number, processID: 7, bundleID: bundle, appName: "Codex", title: "Same title", frame: .zero, isOnScreen: true)
    }
    func shortcut(mic: Bool = false, share: Bool = false, file: Bool = false) throws -> BotShortcut {
        var profile = BotProfile(try #require(BotTemplate.catalog.first { $0.id == "coding" }))
        profile.apps = ["codex"]; profile.mic = mic; profile.share = share
        if file { profile.documents = ["my-resume"] }
        let shortcut = BotShortcut(bundle: "codex", name: "Codex", profile: profile,
            sources: [.init(window: 1, pid: 7, launched: launch), .init(window: 2, pid: 7, launched: launch)], scope: "cfg")
        return try JSONDecoder().decode(BotShortcut.self, from: JSONEncoder().encode(shortcut))
    }
    @Test func sameTitleDoesNotExtendOrTransferAuthority() throws {
        let item = try shortcut(), list = [window(3),window(2),window(1)]
        #expect(item.matches(list, launches: [7: launch], scope: "cfg")?.map(\.id) == [2,1])
        #expect(item.matches([window(1),window(3)], launches: [7: launch], scope: "cfg") == nil)
        #expect(item.matches([window(1),window(2,"other")], launches: [7: launch], scope: "cfg") == nil)
        #expect(item.matches(list, launches: [7: launch.addingTimeInterval(1)], scope: "cfg") == nil)
        #expect(item.matches(list, launches: [7: launch], scope: "different") == nil)
    }
    @Test func explicitConsentRequiredForExtraScopes() throws {
        for entry in try [shortcut(mic: true),shortcut(share: true),shortcut(file: true)] {
            #expect(entry.matches([window(1),window(2)], launches: [7: launch], scope: "cfg") == nil)
        }
    }
}
