// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "CosmosVision",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", revision: "7e73ea3099706a21cf06e478c4440d1e9cdd0830", traits: [])
    ],
    targets: [
        .executableTarget(
            name: "CosmosVision",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
            path: "Sources/CosmosVision",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Vision"),
                .linkedFramework("Speech"),
                .linkedFramework("AVFoundation")
            ]
        )
    ]
)
