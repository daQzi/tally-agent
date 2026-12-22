// swift-tools-version: 6.0

import Foundation
import PackageDescription

let packageDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let openuuReleaseLibDir = "\(packageDir)/../../../third_party/openuu/target/release"
let localSparkleXCFramework = "\(packageDir)/Vendor/Sparkle.xcframework"
let sparkleTarget: Target = FileManager.default.fileExists(atPath: localSparkleXCFramework)
    ? .binaryTarget(name: "Sparkle", path: "Vendor/Sparkle.xcframework")
    : .binaryTarget(
        name: "Sparkle",
        url: "https://github.com/sparkle-project/Sparkle/releases/download/2.10.1/Sparkle-for-Swift-Package-Manager.zip",
        checksum: "4c2e48a3e50ebcc2c88a58a4c7264a1a99c3c31857ce754357afb9cdb323022a"
    )

let package = Package(
    name: "DingPin",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "DingPinCore",
            targets: ["DingPinCore"]
        ),
        .executable(
            name: "DingPin",
            targets: ["DingPin"]
        ),
        .executable(
            name: "tally-hook",
            targets: ["TallyHook"]
        )
    ],
    dependencies: [
        .package(path: "../../../packages/tally-shared-apple")
    ],
    targets: [
        sparkleTarget,
        .systemLibrary(
            name: "COpenUUCore",
            path: "Sources/COpenUUCore"
        ),
        .target(
            name: "DingPinCore",
            dependencies: [
                .product(name: "TallySharedCore", package: "tally-shared-apple")
            ],
            path: "Sources/DingPinCore",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedFramework("Foundation"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreImage"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("Accelerate"),
                .linkedFramework("CryptoKit"),
                .linkedFramework("IOKit"),
                .linkedFramework("OSLog"),
                .linkedLibrary("sqlite3")
            ]
        ),
        .target(
            name: "DingPinVirtualDisplay",
            path: "Sources/DingPinVirtualDisplay",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("Foundation"),
                .linkedFramework("CoreGraphics")
            ]
        ),
        .executableTarget(
            name: "DingPin",
            dependencies: [
                .product(name: "TallySharedCore", package: "tally-shared-apple"),
                .product(name: "TallySharedUI", package: "tally-shared-apple"),
                "DingPinCore",
                "DingPinVirtualDisplay",
                "COpenUUCore",
                "Sparkle"
            ],
            path: "Sources/DingPin",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .unsafeFlags(["-L\(openuuReleaseLibDir)", "-lopenuu_core", "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("ColorSync"),
                .linkedFramework("Carbon"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("OSLog"),
                .linkedFramework("ImageIO"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Security"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("CoreImage"),
                .linkedFramework("Network"),
                .linkedFramework("VideoToolbox"),
                .linkedFramework("IOKit"),
                .linkedFramework("SystemConfiguration"),
                .linkedFramework("UserNotifications")
            ]
        ),
        .executableTarget(
            name: "TallyHook",
            path: "Sources/TallyHook",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "DingPinCoreTests",
            dependencies: [
                "DingPinCore",
                .product(name: "TallySharedCore", package: "tally-shared-apple")
            ],
            path: "Tests/DingPinCoreTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
