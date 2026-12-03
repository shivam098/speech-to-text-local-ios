// swift-tools-version: 5.10
import PackageDescription

// The engines are prebuilt xcframeworks that aren't in git: run scripts/fetch-engines.sh (from the repository root)
// before building, or SwiftPM reports that Engines/whisper.xcframework doesn't exist.
let package = Package(
    name: "OfflineSpeech",
    platforms: [.iOS(.v17)],
    products: [
        .library(name: "OfflineSpeech", targets: ["OfflineSpeech"]),
    ],
    targets: [
        .target(
            name: "OfflineSpeech",
            dependencies: ["whisper", "SherpaOnnxC"],
            resources: [.copy("Resources/Notices")]),
        .binaryTarget(name: "whisper", path: "Engines/whisper.xcframework"),
        .binaryTarget(name: "SherpaOnnxC", path: "Engines/SherpaOnnxC.xcframework"),
        .testTarget(
            name: "OfflineSpeechTests",
            dependencies: ["OfflineSpeech"],
            resources: [.copy("Vectors")]),
    ]
)
