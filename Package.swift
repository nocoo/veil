// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "Veil",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "VeilCore", targets: ["VeilCore"]),
        .executable(name: "Veil", targets: ["Veil"]),
    ],
    targets: [
        .target(
            name: "VeilCore",
            path: "Sources/VeilCore",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("SwiftUI"),
            ]
        ),
        .executableTarget(
            name: "Veil",
            dependencies: ["VeilCore"],
            path: "Sources/Veil",
            exclude: ["Resources"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
            ]
        ),
        .testTarget(
            name: "VeilCoreTests",
            dependencies: ["VeilCore"],
            path: "Tests/VeilCoreTests"
        ),
    ],
    swiftLanguageModes: [.v6]
)
