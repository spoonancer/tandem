// swift-tools-version:6.1
import PackageDescription

let package = Package(
    name: "Tandem",
    platforms: [.macOS(.v15)],
    dependencies: [
        // Speech models that run on this Mac. Pinned, so a build is the same every time.
        // FluidAudio's optional parts stay off: Tandem only listens, and its text-to-speech includes GPL data.
        .package(url: "https://github.com/argmaxinc/argmax-oss-swift", exact: "1.2.0"),
        .package(url: "https://github.com/FluidInference/FluidAudio", exact: "0.18.8", traits: []),
    ],
    targets: [
        // Everything that can be tested without a screen, a microphone or a network.
        .target(name: "TandemCore", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "Tandem", dependencies: ["TandemCore", .product(name: "WhisperKit", package: "argmax-oss-swift"), .product(name: "FluidAudio", package: "FluidAudio")], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "TandemCoreTests", dependencies: ["TandemCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
