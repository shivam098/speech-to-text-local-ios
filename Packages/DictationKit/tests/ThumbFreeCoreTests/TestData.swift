import Foundation

/// The shared test data: tests/vectors (how each test sentence must come out), the same files as in every ThumbFree
/// repo. Vendored from thumbfree-mac; its tests/audio recordings are not copied (this repo stores no audio).
enum TestData {
    /// The package root, found from this file's path: tests/<target>/TestData.swift.
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    static func vectors(_ name: String) -> URL { root.appendingPathComponent("tests/vectors/\(name)") }
}
