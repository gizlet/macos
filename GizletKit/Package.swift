// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GizletKit",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "GizletCore", targets: ["GizletCore"]),
        .library(name: "GizletUI", targets: ["GizletUI"]),
        .executable(name: "GizletDev", targets: ["GizletDev"]),
        .executable(name: "GizletBridge", targets: ["GizletBridge"]),
    ],
    targets: [
        .target(
            name: "GizletCore",
            resources: [
                .copy("Resources/rir-geoip.bin"),
            ],
            linkerSettings: [
                .linkedFramework("DiskArbitration"),
                .linkedFramework("IOKit"),
                .linkedFramework("Security"),
                .linkedLibrary("z"),
            ]
        ),
        .target(name: "GizletUI", dependencies: ["GizletCore"]),
        .executableTarget(name: "GizletDev", dependencies: ["GizletUI"]),
        .target(
            name: "GizletBridgeCore",
            dependencies: ["GizletCore"],
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("CoreImage"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("VideoToolbox"),
            ]
        ),
        .executableTarget(name: "GizletBridge", dependencies: ["GizletBridgeCore"]),
        .testTarget(name: "GizletCoreTests", dependencies: ["GizletCore"], resources: [.copy("Fixtures")]),
        .testTarget(name: "GizletUITests", dependencies: ["GizletUI", "GizletCore"]),
        .testTarget(name: "GizletBridgeTests", dependencies: ["GizletBridgeCore", "GizletCore"]),
    ],
    swiftLanguageModes: [.v5]
)
