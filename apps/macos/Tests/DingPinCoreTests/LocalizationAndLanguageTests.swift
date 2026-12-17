import Foundation
import Testing
@testable import DingPinCore

@Suite("Localization & Multi-Language System")
struct LocalizationAndLanguageTests {
    @Test("AppLanguage defaults to .system and round-trips all 5 supported languages cleanly")
    func testAppLanguagePersistenceDefaults() throws {
        let legacyDecoded = try JSONDecoder().decode(PersistedAppState.self, from: Data("{}".utf8))
        #expect(legacyDecoded.appLanguage == .system)
        #expect(legacyDecoded.visualTheme == .cloudAzure)
        #expect(legacyDecoded.appearanceMode == .system)

        for lang in AppLanguage.allCases {
            var state = PersistedAppState()
            state.appLanguage = lang
            let data = try JSONEncoder().encode(state)
            let roundtripped = try JSONDecoder().decode(PersistedAppState.self, from: data)
            #expect(roundtripped.appLanguage == lang)
        }
    }

    @Test("AppLanguage lproj codes match unified 5-language layout and fallback decode invalid raw values")
    func testAppLanguageCodesAndInvalidFallback() throws {
        #expect(AppLanguage.system.lprojCode == nil)
        #expect(AppLanguage.zhHans.lprojCode == "zh-Hans")
        #expect(AppLanguage.en.lprojCode == "en")
        #expect(AppLanguage.zhHant.lprojCode == "zh-Hant")
        #expect(AppLanguage.ja.lprojCode == "ja")
        #expect(AppLanguage.ko.lprojCode == "ko")

        let badRaw = try JSONDecoder().decode(AppLanguage.self, from: Data("\"fr-FR\"".utf8))
        #expect(badRaw == .system)
    }

    @Test("L10n override state updates safely and falls back cleanly in headless test runs")
    func testL10nOverrideAndFallback() {
        let original = L10n.currentLanguage()
        defer { L10n.setOverrideLanguage(original) }

        L10n.setOverrideLanguage(.en)
        #expect(L10n.currentLanguage() == .en)
        #expect(L10n.tr("nonexistent.key.test", default: "DingPin") == "DingPin")
        #expect(L10n.format("nonexistent.fmt.test", default: "Port %d", 39481) == "Port 39481")

        L10n.setOverrideLanguage(.system)
        #expect(L10n.currentLanguage() == .system)
    }
}
