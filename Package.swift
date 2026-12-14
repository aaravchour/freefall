// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Freefall",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Freefall", targets: ["Freefall"]),
    ],
    targets: [
        // Pure logic with no UI or system side effects, so it can be unit tested.
        .target(name: "FreefallCore"),
        // The menu-bar app: screen capture, input, speech, overlay, orchestration.
        .executableTarget(name: "Freefall", dependencies: ["FreefallCore"]),
        .testTarget(name: "FreefallCoreTests", dependencies: ["FreefallCore"]),
    ],
    swiftLanguageModes: [.v5]
)
