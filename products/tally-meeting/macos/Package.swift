// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "TallyMeeting",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "TallyMeetingCore",
            targets: ["TallyMeetingCore"]
        ),
        .executable(
            name: "TallyMeeting",
            targets: ["TallyMeeting"]
        )
    ],
    dependencies: [
        .package(path: "../../../packages/tally-shared-apple")
    ],
    targets: [
        .target(
            name: "TallyMeetingCore",
            dependencies: [
                .product(name: "TallySharedCore", package: "tally-shared-apple")
            ],
            path: "Sources/TallyMeetingCore",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedFramework("Foundation"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("Accelerate"),
                .linkedFramework("OSLog"),
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "TallyMeeting",
            dependencies: [
                .product(name: "TallySharedCore", package: "tally-shared-apple"),
                .product(name: "TallySharedUI", package: "tally-shared-apple"),
                "TallyMeetingCore"
            ],
            path: "Sources/TallyMeeting",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Speech"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("CoreImage"),
                .linkedFramework("Vision"),
                .linkedFramework("ImageIO"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("PDFKit"),
                .linkedFramework("EventKit"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("Security"),
                .linkedFramework("OSLog"),
                .linkedFramework("UserNotifications")
            ]
        ),
        .testTarget(
            name: "TallyMeetingCoreTests",
            dependencies: [
                "TallyMeetingCore",
                .product(name: "TallySharedCore", package: "tally-shared-apple")
            ],
            path: "Tests/TallyMeetingCoreTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
