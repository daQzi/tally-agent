// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "tally-shared-apple",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "TallySharedCore",
            targets: ["TallySharedCore"]
        ),
        .library(
            name: "TallySharedUI",
            targets: ["TallySharedUI"]
        )
    ],
    targets: [
        .target(
            name: "TallySharedCore",
            path: "Sources/TallySharedCore",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedFramework("Foundation"),
                .linkedFramework("CryptoKit"),
                .linkedFramework("IOKit"),
                .linkedFramework("OSLog"),
                .linkedFramework("Security"),
                .linkedLibrary("sqlite3")
            ]
        ),
        .target(
            name: "TallySharedUI",
            dependencies: ["TallySharedCore"],
            path: "Sources/TallySharedUI",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Carbon"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("IOKit")
            ]
        )
    ]
)
