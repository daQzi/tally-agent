import DingPinCore
import Foundation
import Testing

@Suite("Module 5.3 Appcast Release Manifest & Dock Hosting Config")
struct Module5ReleaseAndLicensingTests {
    @Test("SemanticVersion comparison and AppcastXMLParser multi-item Sparkle feed parsing")
    func semVerAndSparkleAppcastParser() throws {
        #expect(SemanticVersion(parsing: "v0.1.0")! < SemanticVersion(parsing: "0.2.0")!)
        #expect(SemanticVersion(parsing: "0.2.0")! < SemanticVersion(parsing: "0.10.0")!)
        #expect(SemanticVersion(parsing: "0.10.0")! < SemanticVersion(parsing: "1.0.0")!)
        #expect(SemanticVersion(parsing: "1.0.0-beta.1")! < SemanticVersion(parsing: "1.0.0")!)
        #expect(SemanticVersion(parsing: "1.0.0-beta.1")! < SemanticVersion(parsing: "1.0.0-beta.2")!)
        #expect(SemanticVersion(parsing: "1.0.0")! < SemanticVersion(parsing: "1.0.1-beta.1")!)
        #expect(AppcastXMLParser.isNewer(candidateShortVersion: "0.2.0", candidateBuild: "2", thanCurrentShortVersion: "0.1.0", currentBuild: "1"))
        #expect(AppcastXMLParser.isNewer(candidateShortVersion: "0.1.0", candidateBuild: "3", thanCurrentShortVersion: "0.1.0", currentBuild: "2"))
        #expect(!AppcastXMLParser.isNewer(candidateShortVersion: "0.1.0", candidateBuild: "1", thanCurrentShortVersion: "0.1.0", currentBuild: "1"))

        let multiFeed = """
        <?xml version="1.0" encoding="utf-8"?>
        <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
          <channel>
            <title>Tally Releases</title>
            <item>
              <title>Tally 0.1.0</title>
              <pubDate>Thu, 04 Dec 2026 10:00:00 +0000</pubDate>
              <sparkle:version>1</sparkle:version>
              <sparkle:shortVersionString>0.1.0</sparkle:shortVersionString>
              <enclosure url="https://example.com/Tally-0.1.0.dmg" length="1800000" type="application/octet-stream" />
            </item>
            <item>
              <title>Tally 0.2.1</title>
              <pubDate>Fri, 05 Dec 2026 12:00:00 +0000</pubDate>
              <description><![CDATA[New silent passthrough]]></description>
              <sparkle:version>5</sparkle:version>
              <sparkle:shortVersionString>0.2.1</sparkle:shortVersionString>
              <enclosure url="https://example.com/Tally-0.2.1.dmg" length="1950000" sparkle:edSignature="abcSig==" type="application/octet-stream" />
            </item>
          </channel>
        </rss>
        """.data(using: .utf8)!

        let parsed = AppcastXMLParser.parseItems(from: multiFeed)
        #expect(parsed.count == 2)
        let newest = AppcastXMLParser.newestItem(from: multiFeed)
        #expect(newest?.shortVersion == "0.2.1")
        #expect(newest?.buildVersion == "5")
        #expect(newest?.edSignature == "abcSig==")
        #expect(newest?.byteLength == 1_950_000)

        // Round-trip generated XML
        let generatedXML = AppcastXMLParser.generateAppcastXML(item: newest!)
        let roundTripped = AppcastXMLParser.newestItem(from: generatedXML.data(using: .utf8)!)
        #expect(roundTripped?.shortVersion == "0.2.1")
        #expect(roundTripped?.downloadURL == "https://example.com/Tally-0.2.1.dmg")
    }

    @Test("PersistedAppState defaults dockPresenceMode to alwaysInDock for legacy JSON and round-trips new release fields")
    func persistedAppStateDockAndReleaseFieldsLegacyDecode() throws {
        let legacyData = #"{}"#.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(PersistedAppState.self, from: legacyData)
        #expect(decodedLegacy.dockPresenceMode == .alwaysInDock)
        #expect(decodedLegacy.updateFeedURL == PersistedAppState.defaultPublicUpdateFeedURL)
        #expect(decodedLegacy.updateChannel == "stable")

        let emptyFeedPayload = #"{"updateFeedURL":""}"#.data(using: .utf8)!
        let fallbackState = try JSONDecoder().decode(PersistedAppState.self, from: emptyFeedPayload)
        #expect(fallbackState.updateFeedURL == PersistedAppState.defaultPublicUpdateFeedURL)

        var state = PersistedAppState()
        state.dockPresenceMode = .dockWhenWindowOpen
        state.updateFeedURL = "https://releases.tally.example.com/appcast.xml"
        state.updateChannel = "beta"

        let encoded = try JSONEncoder().encode(state)
        let roundTripped = try JSONDecoder().decode(PersistedAppState.self, from: encoded)
        #expect(roundTripped.dockPresenceMode == .dockWhenWindowOpen)
        #expect(roundTripped.updateFeedURL == "https://releases.tally.example.com/appcast.xml")
        #expect(roundTripped.updateChannel == "beta")
    }

    @Test("PersistedAppState defaults visualTheme to cloudAzure, decodes legacy themes, and round-trips settings fields")
    func persistedAppStateVisualThemeLegacyDecodeAndRoundTrip() throws {
        let legacyData = #"{}"#.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(PersistedAppState.self, from: legacyData)
        #expect(decodedLegacy.visualTheme == .cloudAzure)
        #expect(decodedLegacy.openHomeOnLaunch == true)
        #expect(decodedLegacy.appearanceMode == .system)
        #expect(decodedLegacy.playLaunchIntroAnimation == true)
        #expect(decodedLegacy.launchIntroStyle == .optical)

        let legacyMappings: [(String, VisualThemePreset)] = [
            ("cupertinoMist", .cloudAzure),
            ("cloudAzure", .cloudAzure),
            ("nebulaPrism", .graphiteIvory),
            ("appleGraphite", .graphiteIvory),
            ("auroraMint", .emeraldSlate),
            ("sunsetAmber", .warmPaper),
            ("sakuraMist", .warmPaper),
            ("unknownFutureTheme", .cloudAzure)
        ]
        for (rawName, expected) in legacyMappings {
            let payload = #"{"visualTheme":"\#(rawName)"}"#.data(using: .utf8)!
            let decoded = try JSONDecoder().decode(PersistedAppState.self, from: payload)
            #expect(decoded.visualTheme == expected)
        }

        for theme in VisualThemePreset.allCases {
            var state = PersistedAppState()
            state.visualTheme = theme
            state.openHomeOnLaunch = false
            state.appearanceMode = .dark
            state.launchIntroStyle = .matrix
            let encoded = try JSONEncoder().encode(state)
            let roundTripped = try JSONDecoder().decode(PersistedAppState.self, from: encoded)
            #expect(roundTripped.visualTheme == theme)
            #expect(roundTripped.openHomeOnLaunch == false)
            #expect(roundTripped.appearanceMode == .dark)
            #expect(roundTripped.launchIntroStyle == .matrix)
        }
    }
}
