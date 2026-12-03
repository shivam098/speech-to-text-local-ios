import Foundation

/// A loaded speech model, the same contract as ThumbFree's Recognizer (the Android app's Recognizer, the Windows app's
/// IRecognizer). `transcribe` runs on the engine's speech queue, one call at a time; `abort` may be called from any
/// thread, so a cancelled dictation never waits for a result nobody wants. On iOS each call also takes the job's own
/// `cancel` flag, so cancelling one dictation never aborts another call on the same model.
protocol Recognizer: AnyObject, Sendable {
    /// Raw text for 16 kHz mono audio, or nil if aborted, cancelled (`cancel` set) or closed. `preview` trades accuracy
    /// for speed where the engine can; `prompt` is a vocabulary hint only Whisper uses.
    func transcribe(_ samples16k: [Float], preview: Bool, prompt: String?, cancel: Flag?) throws -> String?

    /// Stops the call in progress (or throws its result away); later calls return nil until `resume`.
    func abort()

    func resume()

    /// Frees the model (C#'s `Dispose`); later calls return nil. Safe to call twice.
    func close()
}

extension Recognizer {
    func transcribe(_ samples16k: [Float], preview: Bool, prompt: String? = nil) throws -> String? {
        try transcribe(samples16k, preview: preview, prompt: prompt, cancel: nil)
    }
}

/// Why a model couldn't be loaded or run.
enum SpeechError: Error, Equatable, LocalizedError {
    /// A file isn't there (C#'s FileNotFoundException): the message, and the path or name of the file.
    case notFound(String, String)

    /// An engine rejected a model, or a file isn't what it should be (C#'s InvalidDataException).
    case invalidData(String)

    /// The model was closed (C#'s ObjectDisposedException).
    case closed

    var errorDescription: String? {
        switch self {
        case let .notFound(message, _), let .invalidData(message): return message
        case .closed: return "The speech model was closed."
        }
    }
}
