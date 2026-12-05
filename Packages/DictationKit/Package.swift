// swift-tools-version: 5.10
import PackageDescription

// Shared by the app and the keyboard extension. Nothing here records audio or loads a speech model: the keyboard
// links it too, and keyboards get very little memory.
let package = Package(
    name: "DictationKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "DictationKit", targets: ["DictationKit", "ThumbFreeCore"]),
        .library(name: "DictationStatusKit", targets: ["DictationStatusKit"]),
    ],
    targets: [
        // Vendored from shivam098/thumbfree-mac (Sources/ThumbFreeCore at 2da48f5; Kroko provenance comment corrected): the Mac dictation app's
        // formatter, smart formatting (emails, lists, "actually 4 pm"), live typing, field rules, the word list and
        // History's rules, held to the shared vectors in tests/vectors. Update it by copying, never by editing here.
        .target(name: "ThumbFreeCore"),
        // The iPhone side: the App Group, shared settings, the app <-> keyboard messages, both state machines,
        // History and the voice-activity detector.
        // The widget reads status.json. Don't link the keyboard's defaults, History and IPC into that executable.
        .target(name: "DictationStatusKit"),
        .target(name: "DictationKit", dependencies: ["ThumbFreeCore", "DictationStatusKit"]),
        .testTarget(name: "ThumbFreeCoreTests", dependencies: ["ThumbFreeCore"], path: "tests/ThumbFreeCoreTests"),
        .testTarget(
            name: "DictationKitTests",
            dependencies: ["DictationKit", "ThumbFreeCore"],
            path: "tests/DictationKitTests"),
    ]
)
