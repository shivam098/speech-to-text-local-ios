// swift-tools-version: 5.10
import PackageDescription

// Shared by the app and the keyboard extension. Nothing here records audio or loads a speech model: the keyboard
// links it too, and keyboards get very little memory.
let package = Package(
    name: "DictationKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "DictationKit", targets: ["DictationKit", "ThumbFreeCore"]),
    ],
    targets: [
        // Vendored verbatim from shivam098/thumbfree-mac (Sources/ThumbFreeCore at 2da48f5): the Mac dictation app's
        // formatter, smart formatting (emails, lists, "actually 4 pm"), live typing, field rules, the word list and
        // History's rules, held to the shared vectors in tests/vectors. Update it by copying, never by editing here.
        .target(name: "ThumbFreeCore"),
        // The iPhone side: the App Group, shared settings, the app <-> keyboard messages, both state machines,
        // History and the voice-activity detector.
        .target(name: "DictationKit", dependencies: ["ThumbFreeCore"]),
        .testTarget(name: "ThumbFreeCoreTests", dependencies: ["ThumbFreeCore"], path: "tests/ThumbFreeCoreTests"),
        .testTarget(
            name: "DictationKitTests",
            dependencies: ["DictationKit", "ThumbFreeCore"],
            path: "tests/DictationKitTests"),
    ]
)
