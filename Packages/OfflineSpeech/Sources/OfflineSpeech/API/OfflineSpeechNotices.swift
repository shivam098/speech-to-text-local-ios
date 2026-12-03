import Foundation

/// The licence notices the app must ship for the engines and the models (show them on an acknowledgements screen).
/// They are in the package's resource bundle: whisper.cpp with ggml, sherpa-onnx with ONNX Runtime and the libraries
/// built into them, and the five models with Silero VAD.
public enum OfflineSpeechNotices {
    /// The notice files, sorted by name.
    public static var files: [URL] {
        guard let folder = Bundle.module.url(forResource: "Notices", withExtension: nil),
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
        else { return [] }

        return names.filter { $0.hasSuffix(".txt") }.sorted().map { folder.appendingPathComponent($0) }
    }

    /// Every notice, one after the other.
    public static var text: String {
        files.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n\n")
    }
}
