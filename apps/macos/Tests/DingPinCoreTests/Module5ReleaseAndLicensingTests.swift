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

    @Test("PersistedAppState defaults visualTheme to cloudAzure, decodes legacy themes, and round-trips v0.2 settings fields")
    func persistedAppStateVisualThemeLegacyDecodeAndRoundTrip() throws {
        let legacyData = #"{}"#.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(PersistedAppState.self, from: legacyData)
        #expect(decodedLegacy.visualTheme == .cloudAzure)
        #expect(decodedLegacy.openHomeOnLaunch == true)
        #expect(decodedLegacy.appearanceMode == .system)
        #expect(decodedLegacy.playLaunchIntroAnimation == true)
        #expect(decodedLegacy.launchIntroStyle == .optical)
        #expect(decodedLegacy.pinCornerRadius == 16.0)
        #expect(decodedLegacy.autoHidePinChrome == true)
        #expect(decodedLegacy.defaultSpawnCorner == .topRight)
        #expect(decodedLegacy.defaultInitialScalePercent == 45.0)
        #expect(decodedLegacy.defaultPinFPSMode == .smartDynamic)
        #expect(decodedLegacy.defaultAlwaysOnTop == true)
        #expect(decodedLegacy.defaultShowInAllSpaces == true)
        #expect(decodedLegacy.defaultPinOpacity == 1.0)
        #expect(decodedLegacy.calendarSyncEnabled == false)
        #expect(decodedLegacy.autoDetectMeetingsEnabled == true)
        #expect(decodedLegacy.autoStopMeetingAfterSilenceMinutes == 15)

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
            state.pinCornerRadius = 12.0
            state.defaultSpawnCorner = .bottomRight
            state.defaultPinFPSMode = .fps30
            state.calendarSyncEnabled = true
            let encoded = try JSONEncoder().encode(state)
            let roundTripped = try JSONDecoder().decode(PersistedAppState.self, from: encoded)
            #expect(roundTripped.visualTheme == theme)
            #expect(roundTripped.openHomeOnLaunch == false)
            #expect(roundTripped.appearanceMode == .dark)
            #expect(roundTripped.launchIntroStyle == .matrix)
            #expect(roundTripped.pinCornerRadius == 12.0)
            #expect(roundTripped.defaultSpawnCorner == .bottomRight)
            #expect(roundTripped.defaultPinFPSMode == .fps30)
            #expect(roundTripped.calendarSyncEnabled == true)
        }

        // Legacy PinRecord JSON missing v0.2 fields decodes safely with expected defaults
        let legacyPinJSON = """
        {
          "id": "\(UUID().uuidString)",
          "source": {
            "kind": "window",
            "bundleID": "com.apple.Terminal",
            "appName": "Terminal",
            "windowTitle": "zsh",
            "normalizedCrop": {"x":0,"y":0,"width":1,"height":1},
            "sourceSizePoints": [800, 600]
          },
          "panelFrame": [[10, 20], [340, 240]]
        }
        """.data(using: .utf8)!
        let pin = try JSONDecoder().decode(PinRecord.self, from: legacyPinJSON)
        #expect(pin.isAlwaysOnTop == true)
        #expect(pin.showInAllSpaces == true)
        #expect(pin.frameRateMode == .smartDynamic)
        #expect(pin.scalePercent == 45.0)
    }

    @Test("PersistedAppState defaults edgeDockVerticalRatio to 0.5, clamps bounds, and timeline models format HH:mm:ss timestamps")
    func persistedEdgeDockVerticalRatioAndWallClockTimestamps() throws {
        let legacyData = #"{}"#.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(PersistedAppState.self, from: legacyData)
        #expect(decodedLegacy.edgeDockVerticalRatio == 0.5)

        let outOfRangeJSON = #"{"edgeDockVerticalRatio": 4.2}"#.data(using: .utf8)!
        let clampedDecoded = try JSONDecoder().decode(PersistedAppState.self, from: outOfRangeJSON)
        #expect(clampedDecoded.edgeDockVerticalRatio == 0.95)

        var state = PersistedAppState()
        state.edgeDockVerticalRatio = 0.28
        let encoded = try JSONEncoder().encode(state)
        let roundTripped = try JSONDecoder().decode(PersistedAppState.self, from: encoded)
        #expect(abs(roundTripped.edgeDockVerticalRatio - 0.28) < 0.0001)

        let entry = TranscriptEntry(elapsedSeconds: 12, speaker: .window, text: "Hello", isFinal: true)
        let card = CopilotAnswerCard(triggerReason: .manualAction, questionSummary: "Q", providerLabel: "Test")
        for formatted in [entry.formattedWallClockTime, card.formattedWallClockTime] {
            let parts = formatted.split(separator: ":")
            #expect(formatted.count == 8)
            #expect(parts.count == 3)
            #expect(parts.allSatisfy { $0.count == 2 && $0.allSatisfy(\.isNumber) })
        }
    }

    @Test("DingPin v0.2.0 WindowPickerMode and pinnedDesktop source specs decode cleanly with legacy fallbacks")
    func dingPinV02PickerModesAndDesktopSourceCompatibility() throws {
        // Legacy PersistedAppState missing `windowPickerMode` defaults to `.visualGrid` (DockDoor Liquid Glass)
        let legacyState = try JSONDecoder().decode(PersistedAppState.self, from: #"{}"#.data(using: .utf8)!)
        #expect(legacyState.windowPickerMode == .visualGrid)

        for mode in WindowPickerMode.allCases {
            var state = PersistedAppState()
            state.windowPickerMode = mode
            let data = try JSONEncoder().encode(state)
            let roundTripped = try JSONDecoder().decode(PersistedAppState.self, from: data)
            #expect(roundTripped.windowPickerMode == mode)
        }

        // Legacy PinSourceSpec missing `pinnedWindowIDs` decodes with empty array
        let legacySpecJSON = """
        {
          "kind": "window",
          "bundleID": "com.apple.Terminal",
          "appName": "Terminal",
          "windowTitle": "zsh",
          "normalizedCrop": {"x":0,"y":0,"width":1,"height":1},
          "sourceSizePoints": [800, 600]
        }
        """.data(using: .utf8)!
        let decodedSpec = try JSONDecoder().decode(PinSourceSpec.self, from: legacySpecJSON)
        #expect(decodedSpec.pinnedWindowIDs.isEmpty)

        // New `pinnedDesktop` kind + `pinnedWindowIDs` round-trips properly
        let desktopSpec = PinSourceSpec(
            kind: .pinnedDesktop,
            displayID: 1,
            bundleID: "com.apple.windowserver.desktop",
            appName: "内建视网膜显示器 · 桌面",
            windowTitle: "固定桌面（不随 Spaces 切换）",
            normalizedCrop: .full,
            sourceSizePoints: CGSize(width: 1470, height: 956),
            pinnedWindowIDs: [101, 205, 309]
        )
        let desktopData = try JSONEncoder().encode(desktopSpec)
        let decodedDesktop = try JSONDecoder().decode(PinSourceSpec.self, from: desktopData)
        #expect(decodedDesktop.kind == .pinnedDesktop)
        #expect(decodedDesktop.pinnedWindowIDs == [101, 205, 309])
        #expect(decodedDesktop.displayID == 1)
    }
}
